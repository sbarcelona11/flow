# frozen_string_literal: true

require "test_helper"

# The install page of a package that was revoked or withdrawn, the paths that could switch its rows back on, and
# Uninstall (C15, C16).
class Web::Company::Projects::TemplateInstallRemovalsTest < ActionDispatch::IntegrationTest
  include PackageUpgradeHelper

  setup do
    @company = create(:company)
    @user = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
    @v1 = record_version(px(1))
    @install = install_px(@v1, project: @project, session: UserSession.start!(user: @user))
    @connector = ApiConnector.find_by!(template_install: @install)
    @block = ModuleDefinition.find_by!(template_install: @install)
    @workflow = create(:workflow, scope: @project, name: "Weekly")
  end

  def plain(props) = JSON.parse(props.to_json, symbolize_names: true)

  def revoke(kind = "revoked")
    @v1.revoke!(kind: kind, reason: "leaks data", by: @user)
    Packages::RevocationSweepJob.perform_now([ @v1.id ])
  end

  def block_step
    operation = @connector.api_operations.find_by!(name: "list_items")
    @workflow.steps.create!(name: "List", position: 1, kind: "action",
                            kind_config: { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "read",
                                           "block" => "acme/list-items@1" })
  end

  test "a revoked install says so with the reason, offers no update, and lists what blocks its removal" do
    record_version(px(2))
    step = block_step
    revoke
    sign_in_as(@user)

    get company_project_template_install_path(@project, @install)

    assert_inertia_props do |shipped|
      props = plain(shipped)
      props[:revocation] == { kind: "revoked", reason: "leaks data" } && props[:update].nil? &&
        props[:uninstall] == { uninstalledAt: nil, canUninstall: true,
                               blockers: [ { workflow: { id: @workflow.id, name: "Weekly" }, step: { id: step.id, name: "List" },
                                             what: "uses block acme/list-items@1" } ] }
    end
  end

  test "a withdrawn install keeps working and says it was withdrawn" do
    revoke("withdrawn")
    sign_in_as(@user)

    get company_project_template_install_path(@project, @install)

    assert_inertia_props { |shipped| plain(shipped)[:revocation] == { kind: "withdrawn", reason: "leaks data" } }
    assert @connector.reload.enabled?
  end

  test "no web path switches a revoked row back on" do
    revoke
    sign_in_as(@user)
    operation = @connector.api_operations.find_by!(name: "list_items")

    post enable_company_project_module_definition_path(@project, @block)
    assert_response :unprocessable_content
    patch company_project_api_connector_path(@project, @connector), params: { api_connector: { enabled: "1" } }
    patch company_project_api_connector_api_operation_path(@project, @connector, operation), params: { api_operation: { enabled: "1" } }
    @block.update_columns(reviewed_at: nil)
    post approve_company_project_module_definition_path(@project, @block), params: { expected_digest: Authoring::Review.digest_for(@block) }
    assert_response :unprocessable_content

    assert_equal [ false, false, false ], [ @block.reload.enabled?, @connector.reload.enabled?, operation.reload.enabled? ]
  end

  test "uninstall is refused with the list while a step uses the block, and removes the install once it is detached" do
    step = block_step
    sign_in_as(@user)

    delete company_project_template_install_path(@project, @install)

    assert_response :unprocessable_content
    assert_inertia_props { |shipped| plain(shipped)[:uninstall][:blockers].pluck(:what) == [ "uses block acme/list-items@1" ] }
    assert_nil @install.reload.uninstalled_at

    step.update!(deleted_at: Time.current)
    delete company_project_template_install_path(@project, @install)

    assert_redirected_to company_project_template_install_path(@project, @install)
    assert @install.reload.uninstalled_at
    assert [ @connector.reload, @block.reload ].all?(&:archived?)
  end

  test "an impersonated session or a viewer can't uninstall" do
    viewer = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @company.company_memberships.find_by!(user: viewer).update!(role: "viewer")
    sign_in_as(viewer)
    delete company_project_template_install_path(@project, @install)
    assert_nil @install.reload.uninstalled_at

    sign_in_as(@user)
    UserSession.where(user: @user).update_all(impersonator_id: create(:user, :super_admin).id)
    delete company_project_template_install_path(@project, @install)

    assert_nil @install.reload.uninstalled_at
    assert_not @connector.reload.archived?
  end
end
