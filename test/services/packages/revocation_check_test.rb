# frozen_string_literal: true

require "test_helper"

# What a revoked package version leaves behind (C15): the steps that still name its operations or blocks are refused at
# run start, at save-time checks and in the action pipeline, each with the publisher's reason. A withdrawn version is
# not a revocation and changes nothing.
class Packages::RevocationCheckTest < ActiveSupport::TestCase
  include PackageUpgradeHelper

  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
    @v1 = record_version(px(1))
    @install = install_px(@v1, project: @project, session: UserSession.start!(user: @user))
    @list = ApiOperation.find_by!(name: "list_items", template_install: @install)
    @workflow = create(:workflow, scope: @project, name: "Weekly")
  end

  def revoke(kind: "revoked", reason: "leaks data")
    @v1.revoke!(kind: kind, reason: reason, by: @user)
    Packages::RevocationSweepJob.perform_now([ @v1.id ])
  end

  def rest_step(name, block: nil)
    config = { "target" => "rest_operation", "api_operation_id" => @list.id, "effect" => "read", "block" => block }.compact
    @workflow.steps.create!(name: name, position: @workflow.steps.count + 1, kind: "action", kind_config: config)
  end

  test "a step on a revoked operation or block is named with the publisher's reason" do
    rest_step("List")
    rest_step("Listed by block", block: "acme/list-items@1")
    revoke

    errors = Packages::RevocationCheck.errors(@workflow, project: @project)

    assert_equal [
      %("List": its connector Px API was revoked by its publisher: leaks data),
      %("Listed by block": its connector Px API was revoked by its publisher: leaks data)
    ], errors
  end

  test "a revoked block is reported even when its connector is not revoked, and so is a composite instance of it" do
    other = create(:api_connector, scope: @project, name: "Local API")
    local = create(:api_operation, api_connector: other, name: "local_list", http_method: "GET", path: "/l", effect: "read")
    rest_step("Block step", block: "acme/list-items@1")
    @workflow.steps.create!(name: "Instance node", position: 2, kind: "action",
                            kind_config: { "target" => "rest_operation", "api_operation_id" => local.id, "effect" => "read" },
                            composite: { "ref" => "acme/list-items@1", "instance" => SecureRandom.uuid, "node" => "list" })
    blocks = create(:package_version, revoked_at: Time.current, revocation_kind: "revoked", revocation_reason: "bad block")
    blocks_install = TemplateInstall.create!(project: @project, namespace: blocks.namespace, slug: blocks.slug, version: blocks.version,
                                             package_digest: blocks.package_digest, package_version: blocks, installed_by: @user,
                                             idempotency_key: "blocks")
    ModuleDefinition.find_by!(template_install: @install).update_columns(template_install_id: blocks_install.id)

    errors = Packages::RevocationCheck.errors(@workflow, project: @project)

    assert_equal [ %("Block step": its block acme/list-items@1 was revoked by its publisher: bad block),
                   %("Instance node": its block acme/list-items@1 was revoked by its publisher: bad block) ], errors
    assert_equal "This action's block acme/list-items@1 was revoked by its publisher: bad block",
                 Packages::RevocationCheck.new(@project).refusal(@workflow.steps.first.kind_config)
  end

  test "a version is refused the moment it is revoked, before any sweep has stamped its rows" do
    step = rest_step("Listed by block", block: "acme/list-items@1")
    @v1.revoke!(kind: "revoked", reason: "leaks data", by: @user)

    assert ApiConnector.find_by!(template_install: @install).enabled?, "nothing was swept yet"
    assert_equal [ %("Listed by block": its connector Px API was revoked by its publisher: leaks data) ],
                 Packages::RevocationCheck.errors(@workflow, project: @project)
    assert_equal "This action's connector Px API was revoked by its publisher: leaks data",
                 Packages::RevocationCheck.new(@project).refusal(step.kind_config)
    assert_equal "This action's block acme/list-items@1 was revoked by its publisher: leaks data",
                 Packages::RevocationCheck.new(@project).refusal(step.kind_config.except("api_operation_id", "target"))
  end

  test "a withdrawn version is not a revocation" do
    rest_step("List", block: "acme/list-items@1")
    revoke(kind: "withdrawn", reason: "moved")

    assert_empty Packages::RevocationCheck.errors(@workflow, project: @project)
    assert ApiConnector.find_by!(template_install: @install).enabled?
  end

  test "the builder and the save-time target check say the publisher revoked it" do
    step = rest_step("List", block: "acme/list-items@1")
    revoke

    issues = DataFlow::Check.for_workflow(@workflow, project: @project).errors.select { |issue| issue.code == "package_revoked" }
    assert_equal [ [ step.id.to_s, "This action's connector Px API was revoked by its publisher: leaks data" ] ],
                 issues.map { |issue| [ issue.step_key, issue.message ] }
    assert_equal [ "This action's connector Px API was revoked by its publisher: leaks data" ],
                 Actions::TargetCheck.errors(@project, step.kind_config)
  end

  test "the registry marks a revoked block invalid with the reason" do
    revoke

    entry = Modules::Registry.new(@project).block("acme/list-items@1")

    assert_equal [ "invalid", "was revoked by its publisher: leaks data" ], [ entry.status, entry.reason ]
    assert_includes Modules::Registry.new(@project, include_awaiting_review: true).blocks.map { |e| [ e.key, e.status ] },
                    [ "acme/list-items@1", "invalid" ]
  end

  test "a publisher's reason is kept to one plain line" do
    rest_step("List")
    revoke(reason: "line one\nline two #{'x' * 400}")

    message = Packages::RevocationCheck.errors(@workflow, project: @project).sole

    assert_no_match(/\n/, message)
    assert_operator message.length, :<, 400
  end
end
