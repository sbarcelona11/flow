# frozen_string_literal: true

require "test_helper"

# Page render-smoke: the project-scoped Workflows controller renders two Inertia
# pages — Projects/Workflows/WorkflowsPage (#index) and
# Projects/Workflows/BuilderPage (#builder). Happy-path render contract,
# complementing workflows_authorization_test.rb (permit/forbid matrix).
class Web::Company::Projects::WorkflowsRenderTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    Bullet.enable = false # list pages trip the unused-eager-loading gate
    sign_in_as(@user)
  end

  teardown { Bullet.enable = true }

  test "index renders the workflows page with the project's workflows" do
    create(:workflow, scope: @project)

    get company_project_workflows_path(@project)

    assert_response :success
    assert_inertia_page "Projects/Workflows/WorkflowsPage"
  end

  test "builder renders the workflow builder page for a project workflow" do
    workflow = create(:workflow, scope: @project)

    get builder_company_project_workflow_path(@project, workflow)

    assert_response :success
    assert_inertia_page "Projects/Workflows/BuilderPage"
  end

  # The run modal preselects this runtime. Without it the modal fell back to the
  # first configured credential — an arbitrary row order, so a member whose
  # default is Claude could get a Cursor run.
  test "index carries the membership's default agent runtime for the run modal" do
    create(:agent_credential, user: @user, company: @company, agent_type: "cursor_cli")
    claude = create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
    @user.company_memberships.sole.update!(default_agent_credential: claude)

    get company_project_workflows_path(@project)

    assert_inertia_page "Projects/Workflows/WorkflowsPage"
    assert_inertia_props defaultAgentRuntime: "claude_code"
  end

  test "builder carries the membership's default agent runtime for the run modal" do
    workflow = create(:workflow, scope: @project)
    create(:agent_credential, user: @user, company: @company, agent_type: "cursor_cli")
    claude = create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
    @user.company_memberships.sole.update!(default_agent_credential: claude)

    get builder_company_project_workflow_path(@project, workflow)

    assert_inertia_page "Projects/Workflows/BuilderPage"
    assert_inertia_props defaultAgentRuntime: "claude_code"
  end

  test "the builder lists runnable workflows with their inputs and outputs" do
    workflow = create(:workflow, scope: @project, name: "Parent")
    inputs = [ { "name" => "client_name", "label" => "Client", "type" => "aixle/string@1", "required" => true } ]
    body = create(:workflow, scope: @project, name: "Client report", config: { "inputs" => inputs })
    report = create(:step, workflow: body, name: "Write", position: 1,
                           output_asset_specs: [ { "name" => "report.md", "asset_type" => "file", "required" => true } ])
    create(:step, workflow: body, name: "Pick any", position: 2,
                  output_asset_specs: [ { "name_pattern" => "chart-.*", "asset_type" => "file", "required" => false } ])
    create(:workflow, scope: @project, name: "Client report", draft_of: body)
    create(:workflow, scope: @project, name: "Archived body", deleted_at: Time.current)
    create(:workflow, scope: create(:project, company: @company, owner: @user), name: "Elsewhere")

    get builder_company_project_workflow_path(@project, workflow)
    inertia_load_deferred_props("resources")

    assert_inertia_props do |props|
      listed = props[:runnableWorkflows]
      assert_equal [ "Client report" ], listed.pluck(:name)
      entry = listed.first
      assert_equal body.id, entry[:id]
      assert_equal [ { "name" => "client_name", "label" => "Client", "type" => "aixle/string@1", "required" => true, "default" => nil } ], entry[:inputs]
      assert_equal [ { "stepKey" => report.id.to_s, "stepName" => "Write", "outputName" => "report.md", "type" => "aixle/string@1" } ], entry[:outputs]
      assert_equal "read", entry[:effect]
      assert_equal({ "cents" => 0, "agents" => true }, entry[:estimate])
      true
    end
  end

  test "a draft does not offer its live workflow or itself" do
    live = create(:workflow, scope: @project, name: "Live")
    create(:workflow, scope: @project, name: "Other")
    create(:workflow, scope: @project, name: "Live", draft_of: live)

    get draft_company_project_workflow_path(@project, live)
    inertia_load_deferred_props("resources")

    assert_inertia_props { |props| props[:runnableWorkflows].pluck(:name) == [ "Other" ] }
  end
end
