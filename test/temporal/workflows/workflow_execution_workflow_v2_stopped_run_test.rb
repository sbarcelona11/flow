# frozen_string_literal: true

require "test_helper"

# A run cancelled in the database before its step began (a child whose row was cancelled while its start was in flight)
# reaches the guarded activities with the production code. The execution must end as a cancelled run does: it completes, the
# run stays cancelled and nobody is told it failed.
module Workflows
  class WorkflowExecutionWorkflowV2StoppedRunTest < ActiveSupport::TestCase
    %w[agent approval wait].each do |kind|
      test "a run cancelled before its #{kind} step began ends cancelled without a failure entry" do
        company = create(:company)
        user = create(:user, company: company)
        project = create(:project, company: company, owner: user)
        create(:agent_credential, user: user, company: company)
        board = create(:board, project: project)
        task = create(:board_task, board: board, board_column: create(:board_column, board: board))
        workflow = create(:workflow, scope: project)
        config = { "approval" => { "timeout_seconds" => 3600 }, "wait" => { "delay_seconds" => 60 } }.fetch(kind, {})
        step = with_feature(:workflow_action_steps, true, company: company) do
          with_feature(:workflow_control_nodes, true, company: company) do
            attributes = kind == "agent" ? {} : { agent: nil, kind_config: config }
            create(:step, workflow: workflow, name: "Only", position: 1, kind: kind, **attributes)
          end
        end
        run = WorkflowService.enqueue(workflow: workflow, project: project, user: user, source: :web)
        run.update_columns(state: "cancelled", stop_requested_at: Time.current, board_task_id: task.id)
        scenario = TemporalHistories::Scenario.new(name: "stopped_#{kind}", workflow: WorkflowExecutionWorkflowV2,
          input: { "workflow_run_id" => run.id }, activities: TemporalHistories.real_activities)

        outcome, = TemporalHistories.run(scenario)

        assert_equal :completed, outcome
        assert_equal "cancelled", run.reload.state
        assert_equal "cancelled", run.step_runs.find_by!(step: step).state
        assert_empty BoardActivity.where(board_task: task, event_type: :workflow_failed)
      end
    end
  end
end
