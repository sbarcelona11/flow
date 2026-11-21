# frozen_string_literal: true

require "test_helper"

# The board's "Retry run" starts a new run of the column's workflow, which runs
# its action steps again — so it asks the same resend question the run page does.
class Api::V1::Projects::Board::TaskTriggerResendTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    ColumnWorkflowBinding.create!(board_column: column, workflow: @workflow, trigger_mode: :manual, cooldown_seconds: 0)
    @task = create(:board_task, board: board, board_column: column)
    sign_in_as(@user)
  end

  test "a retry that would send an action again is refused until confirmed, and lists the action" do
    failed_run_with_sent_action

    assert_no_difference("WorkflowRun.count") do
      post trigger_workflow_api_v1_project_task_path(@project, @task), as: :json
    end

    assert_response :unprocessable_entity
    assert_equal [ "This retry would send these actions again: Billing · create_invoice. Check them, then confirm." ],
                 response.parsed_body["errors"]
    assert_equal [ { "stepRunId" => @action_run.id, "stepId" => @action_run.step_id, "stepName" => "Invoice",
                     "targetLabel" => "Billing · create_invoice", "effect" => "write", "outcome" => "succeeded" } ],
                 response.parsed_body["resendableActions"]
  end

  test "a confirmed retry starts the new run" do
    failed_run_with_sent_action
    mock_workflow_execution_start

    assert_difference("WorkflowRun.count", 1) do
      post trigger_workflow_api_v1_project_task_path(@project, @task), params: { confirm_resend: true }, as: :json
    end

    assert_response :success
  end

  test "a retry with nothing to send again needs no confirmation" do
    create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user, board_task: @task)
    mock_workflow_execution_start

    assert_difference("WorkflowRun.count", 1) do
      post trigger_workflow_api_v1_project_task_path(@project, @task), as: :json
    end

    assert_response :success
  end

  private

  def failed_run_with_sent_action
    server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing",
                                                     snapshot_tools: [ { "name" => "create_invoice" } ])
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user, board_task: @task)
    config = { "target" => "mcp_tool", "mcp_server_id" => server.id, "tool" => "create_invoice", "effect" => "write" }
    action = with_feature(:workflow_action_steps, true, company: @company) do
      create(:step, workflow: @workflow, position: 10, name: "Invoice", kind: "action", kind_config: config)
    end
    @action_run = create(:step_run, :failed, workflow_run: run, step: action)
    ActionCall.create!(step_run: @action_run, target_type: "mcp_tool", mcp_server: server, tool_name: "create_invoice",
                       effect: "write", arguments: {}, attempted_at: Time.current).finish!(outcome: "succeeded")
  end
end
