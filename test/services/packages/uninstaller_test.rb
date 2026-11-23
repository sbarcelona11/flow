# frozen_string_literal: true

require "test_helper"

# Uninstalling a package install (C16): refused, with the list, while anything still uses what it created; otherwise its
# connectors and modules are archived and the install is marked, and everything else stays.
class Packages::UninstallerTest < ActiveSupport::TestCase
  include PackageUpgradeHelper

  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
    @session = UserSession.start!(user: @user)
    @v1 = record_version(px(1))
    @install = install_px(@v1, project: @project, session: @session)
    @connector = ApiConnector.find_by!(template_install: @install)
    @list = @connector.api_operations.find_by!(name: "list_items")
    @block = ModuleDefinition.find_by!(template_install: @install)
    @workflow = create(:workflow, scope: @project, name: "Weekly")
  end

  def uninstall(install = @install) = Packages::Uninstaller.new(install: install.reload, user: @user).call

  def block_step
    config = { "target" => "rest_operation", "api_operation_id" => @list.id, "effect" => "read", "block" => "acme/list-items@1" }
    @workflow.steps.create!(name: "List", position: 1, kind: "action", kind_config: config)
  end

  test "it is refused with the list while a step uses the block, and succeeds once the step is detached" do
    step = block_step

    refused = uninstall

    assert_equal false, refused.ok # rubocop:disable Minitest/RefuteFalse
    assert_equal [ { workflow: { id: @workflow.id, name: "Weekly" }, step: { id: step.id, name: "List" },
                     what: "uses block acme/list-items@1" } ], refused.blockers
    assert_nil @install.reload.uninstalled_at
    assert_nil @block.reload.archived_at

    step.update!(deleted_at: Time.current)
    done = uninstall

    assert done.ok
    assert_empty done.blockers
    assert_equal @user, @install.reload.uninstalled_by
    assert @install.uninstalled_at
    assert [ @connector.reload, @block.reload ].all? { |row| row.archived? && !row.enabled? }
    assert_empty ApiConnector.for_project(@project).where(template_install: @install)
    audit = Audit.find_by!(auditable: @install, action: "package.uninstalled")
    assert_equal [ @project, "acme/px-api@1", { "ApiConnector" => 1, "ModuleDefinition" => 1, "MCPServer" => 0 } ],
                 [ audit.associated, audit.audited_changes["ref"], audit.audited_changes["archived"] ]
  end

  test "uninstalling archives and disables the MCP servers the install brought" do
    server = create(:mcp_server, scope: @project, template_install: @install)
    unrelated = create(:mcp_server, scope: @project)

    assert uninstall.ok

    assert_equal [ true, false ], [ server.reload.archived?, server.enabled ]
    assert_equal 1, Audit.find_by!(auditable: @install, action: "package.uninstalled").audited_changes.dig("archived", "MCPServer")
    assert_equal [ false, true ], [ unrelated.reload.archived?, unrelated.enabled ]
  end

  test "a step on one of its operations without a block also blocks, and config items and workflows stay" do
    @workflow.steps.create!(name: "Raw call", position: 1, kind: "action",
                            kind_config: { "target" => "rest_operation", "api_operation_id" => @list.id, "effect" => "read" })

    assert_equal [ "calls Px API · GET /items" ], uninstall.blockers.pluck(:what)

    @workflow.steps.update_all(deleted_at: Time.current)
    assert uninstall.ok
    assert ConfigItem.exists?(name: "PX_TOKEN", scope: @project)
    assert_not @workflow.reload.deleted?
  end

  test "a dependency another install still requires is refused, and a block elsewhere that calls its connector blocks too" do
    api = api_package("dep-api", connector: "Dep API")
    api_version = record_version(api)
    report = api_package("dep-report", connector: "Report API", requires: [ api ])
    root = Templates::Installer.new(package_version: record_version(report), user: @user, target: { project: @project },
                                    idempotency_key: "dep", reviewer: Authoring::Review.web_reviewer(user_session: @session)).apply.install
    dependency = @project.template_installs.find_by!(package_version: api_version)
    local = create(:module_definition, scope: @project, namespace: "local", slug: "uses-px", kind: "block",
                                       manifest: block_manifest("local", "uses-px", connection: "Px API", operation: "list_items"))
    local.update_columns(bound_connection_type: "ApiConnector", bound_connection_id: @connector.id)

    assert_equal [ "acme/dep-report@1 depends on it" ], uninstall(dependency).blockers.pluck(:what)
    assert_equal [ "block local/uses-px@1 calls Px API" ], uninstall.blockers.pluck(:what)

    assert uninstall(root).ok
    assert uninstall(dependency).ok
  end

  test "a running step on one of its operations blocks, even when the step was since removed" do
    step = block_step
    run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
    create(:step_run, :running, workflow_run: run, step: step)
    step.update!(deleted_at: Time.current)

    assert_equal [ "is running now; wait for the run to end" ], uninstall.blockers.pluck(:what)
  end

  test "an upgraded install takes the version it replaced with it, and a removed install can't be removed again" do
    v2 = record_version(px(2))
    upgrader = Packages::Upgrader.new(install: @install, to: v2, user: @user)
    plan = upgrader.plan
    new_install = Packages::Upgrader.new(install: @install, to: v2, user: @user)
                                    .apply!(reviewer: Authoring::Review.web_reviewer(user_session: @session), confirmed_digest: plan.digest,
                                            acknowledged: true, confirmed_secrets: []) do |result|
      approve_all(result.created_records, project: @project, session: @session)
    end.install

    assert uninstall(new_install).ok
    assert @install.reload.uninstalled_at
    assert_empty ModuleDefinition.for_project(@project)
    assert_equal [ "this install was already removed" ], uninstall(new_install).blockers.pluck(:what)
  end

  test "an install whose version was revoked can still be removed" do
    @v1.revoke!(kind: "revoked", reason: "leaks data", by: @user)
    Packages::RevocationSweepJob.perform_now([ @v1.id ])

    assert uninstall.ok
    assert @connector.reload.archived?
  end
end
