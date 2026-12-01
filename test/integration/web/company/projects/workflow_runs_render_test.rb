# frozen_string_literal: true

require "test_helper"

# Page render-smoke: the project-scoped WorkflowRuns controller renders
# Projects/WorkflowRuns/ShowPage (#show); #index now redirects into the unified
# Sessions & Runs list. Happy-path render contract, complementing
# workflow_runs_authorization_test.rb (permit/forbid matrix).
class Web::Company::Projects::WorkflowRunsRenderTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    Bullet.enable = false # eager-loaded collections trip the unused-eager-loading gate
    sign_in_as(@user)
  end

  teardown { Bullet.enable = true }

  test "index redirects to the unified sessions and runs list, filtered to runs" do
    create_list(:workflow_run, 2, workflow: @workflow, project: @project, user: @user)

    get company_project_workflow_runs_path(@project)

    assert_redirected_to company_project_sessions_path(@project, type: "run")
  end

  test "show renders the workflow run page for a run in the project" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)

    get company_project_workflow_run_path(@project, run)

    assert_response :success
    assert_inertia_page "Projects/WorkflowRuns/ShowPage"
    assert_inertia_props do |props|
      props[:run][:id] == run.id
    end
  end

  test "show reports the workflow's description and the run's rolled-up token total" do
    workflow = create(:workflow, scope: @project, description: "Ships the release")
    run = create(:workflow_run, workflow: workflow, project: @project, user: @user)
    step_one = create(:step, workflow: workflow, position: 1)
    step_two = create(:step, workflow: workflow, position: 2)
    session_one = create(:terminal_session, session_type: "workflow_step", project: @project, user: @user,
                                             total_tokens: 100)
    session_two = create(:terminal_session, session_type: "workflow_step", project: @project, user: @user,
                                             total_tokens: 250)
    create(:step_run, workflow_run: run, step: step_one, terminal_session: session_one)
    create(:step_run, workflow_run: run, step: step_two, terminal_session: session_two)

    get company_project_workflow_run_path(@project, run)

    assert_response :success
    assert_inertia_props do |props|
      props[:run][:workflowDescription] == "Ships the release" && props[:run][:totalTokens] == 350
    end
  end

  test "show carries the caps and the live spend, reading the ledger once however many steps there are" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, budget_cents: 500)
    steps = create_list(:step, 3, workflow: @workflow, budget_cents: 100)
    steps.each do |step|
      session = create(:terminal_session, session_type: "workflow_step", project: @project, user: @user)
      UsageStatistic.create!(terminal_session: session, cost_cents: 10)
      create(:step_run, workflow_run: run, step: step, terminal_session: session, budget_cents: 100)
    end

    ledger_reads = 0
    counter = ->(*, payload) { ledger_reads += 1 if payload[:sql].include?("usage_statistics") && payload[:sql].include?("action_calls") }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      get company_project_workflow_run_path(@project, run)
    end

    assert_response :success
    assert_equal 2, ledger_reads, "one grouped read for the steps and one for the run total, not one per step"
    assert_inertia_props do |props|
      props[:run][:budgetCents] == 500 && props[:run][:budgetSpentCents] == 30 &&
        props[:run][:stepRuns].all? { |sr| sr[:budgetCents] == 100 && sr[:budgetSpentCents] == 10 }
    end
  end

  test "show has no budget fields for a run without caps" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)
    create(:step_run, workflow_run: run, step: create(:step, workflow: @workflow))

    get company_project_workflow_run_path(@project, run)

    assert_inertia_props do |props|
      props[:run][:budgetCents].nil? && props[:run][:budgetSpentCents].nil? &&
        props[:run][:stepRuns].all? { |sr| sr[:budgetCents].nil? && sr[:budgetStop].nil? }
    end
  end

  test "show links the child run a Run a workflow node started and names the parent on the child's page" do
    body = create(:workflow, scope: @project, name: "Client report")
    step = with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        create(:step, workflow: @workflow, name: "Run report", kind: "run_workflow", kind_config: { "workflow_id" => body.id })
      end
    end
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    node = create(:step_run, workflow_run: run, step: step, state: "running")
    child = create(:workflow_run, :running, workflow: body, project: @project, user: @user, parent_step_run: node,
                                            root_run_id: run.id, source: "parent_step")

    get company_project_workflow_run_path(@project, run)
    assert_inertia_props do |props|
      props[:run][:stepRuns].first[:childRuns] == [ { "id" => child.id, "workflowName" => "Client report", "state" => "running" } ]
    end

    get company_project_workflow_run_path(@project, child)
    assert_inertia_props do |props|
      props[:run][:parent] == { "runId" => run.id, "workflowName" => @workflow.name, "stepName" => "Run report", "itemIndex" => nil,
                                "itemKey" => nil, "itemsTotal" => nil }
    end
  end

  test "show reads the same number of rows however many child runs a node started" do
    body = create(:workflow, scope: @project, name: "Client report")
    body_step = create(:step, workflow: body, name: "Write")
    step = with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        create(:step, workflow: @workflow, name: "Run report", kind: "run_workflow", kind_config: { "workflow_id" => body.id })
      end
    end
    run_with = lambda do |children|
      run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
      node = create(:step_run, workflow_run: run, step: step, state: "running")
      children.times do
        child = create(:workflow_run, :running, workflow: body, project: @project, user: @user, parent_step_run: node, root_run_id: run.id, source: "parent_step")
        session = create(:terminal_session, :agent_session, project: @project, user: @user, state: "ready")
        create(:step_run, workflow_run: child, step: body_step, terminal_session: session)
      end
      run
    end
    queries = lambda do |run|
      count = 0
      counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get company_project_workflow_run_path(@project, run) }
      count
    end
    queries.call(run_with.call(1))
    one = queries.call(run_with.call(1))
    four = queries.call(run_with.call(4))

    assert_equal one, four
  end
end
