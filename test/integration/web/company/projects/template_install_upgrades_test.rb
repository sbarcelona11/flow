# frozen_string_literal: true

require "test_helper"

# The upgrade page of a package install: the plan with its digest, and an apply bound to it (C13).
class Web::Company::Projects::TemplateInstallUpgradesTest < ActionDispatch::IntegrationTest
  include PackageUpgradeHelper

  setup do
    @company = create(:company)
    @user = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
    @install = install_px(record_version(px(1)), project: @project, session: UserSession.start!(user: @user))
    @connector = ApiConnector.for_project(@project).sole
    ops = operations + [ { "name" => "archive_item", "http_method" => "POST", "path" => "/items/archive", "effect" => "write",
                           "input_schema" => { "type" => "object" } } ]
    @v2 = record_version(px(2, connectors: [ connector(host: "api2.example.com", ops: ops) ]))
  end

  def plan_digest = Packages::Upgrader.new(install: @install.reload, to: @v2, user: @user).plan.digest

  def plain(props) = JSON.parse(props.to_json, symbolize_names: true)

  def apply(**params)
    post company_project_template_install_upgrade_path(@project, @install), params: { version: 2 }.merge(params)
  end

  test "the install page offers the update, and the upgrade page shows the host change, the secret and the new block" do
    sign_in_as(@user)

    get company_project_template_install_path(@project, @install)
    assert_inertia_props do |shipped|
      plain(shipped)[:update] == { version: 2, ref: "acme/px-api@2",
                                   path: new_company_project_template_install_upgrade_path(@project, @install, version: 2) }
    end

    get new_company_project_template_install_upgrade_path(@project, @install, version: 2)

    assert_response :success
    assert_inertia_props do |shipped|
      plan = plain(shipped)[:plan]
      plan[:digest] == plan_digest && plan[:blockers] == [] &&
        plan[:connectors].sole[:changes].include?("Calls api2.example.com instead of api.example.com") &&
        plan[:secrets].sole.values_at(:id, :item, :hostTo, :status) == [ "px.config_item_name", "PX_TOKEN", "api2.example.com", "confirm" ] &&
        plan[:modules].sole.values_at(:ref, :action, :previous) == [ "acme/list-items@2", "create", "acme/list-items@1" ] &&
        plan[:callouts].pluck(:kind) == %w[host_changed secret_destination]
    end
  end

  test "apply upgrades as the person, approves what the version adds, and keeps the secret only when confirmed" do
    sign_in_as(@user)

    apply(digest: plan_digest, acknowledged: "1", confirmed_secrets: [ "px.config_item_name" ])

    upgraded = @project.template_installs.find_by!(upgraded_from: @install)
    assert_redirected_to company_project_template_install_path(@project, upgraded)
    assert_equal [ "api2.example.com", { "config_item_name" => "PX_TOKEN" } ], [ @connector.reload.host, @connector.auth_config ]
    added = @connector.api_operations.find_by!(name: "archive_item")
    block = ModuleDefinition.for_project(@project).find_by!(version: 2)
    assert_equal [ [ true, @user ], [ true, @user ] ], [ [ added.enabled, added.reviewed_by ], [ block.enabled, block.reviewed_by ] ]
    assert Audit.exists?(action: "package.upgraded", auditable: upgraded)
  end

  test "a stale digest answers 409 and changes nothing; unacknowledged callouts change nothing either" do
    sign_in_as(@user)
    stale = plan_digest
    @project.config_items.create!(name: "PX_TOKEN_2", item_type: "secret", value: "x")

    apply(digest: stale, acknowledged: "1")
    assert_response :conflict
    assert_inertia_props { |shipped| plain(shipped)[:error].include?("changed since you reviewed it") }

    apply(digest: plan_digest)
    assert_response :unprocessable_content
    assert_equal [ 1, "api.example.com" ], [ @project.template_installs.count, @connector.reload.host ]
  end

  test "a version of another package, a withdrawn target and an impersonated session are refused" do
    sign_in_as(@user)
    other = record_version(Templates::Package.new(definition: px(3).definition.merge("slug" => "other-api"), files: px(3).files))

    get new_company_project_template_install_upgrade_path(@project, @install, version: other.version)
    assert_response :not_found

    @v2.revoke!(kind: "withdrawn", reason: "broken", by: @user)
    apply(digest: plan_digest, acknowledged: "1")
    assert_response :unprocessable_content
    assert_inertia_props { |shipped| plain(shipped)[:plan][:blockers].include?("version 2 was withdrawn by its publisher: broken") }

    UserSession.where(user: @user).update_all(impersonator_id: create(:user, :super_admin).id)
    apply(digest: plan_digest, acknowledged: "1")
    assert_response :redirect
    assert_equal 1, @project.template_installs.count
  end
end
