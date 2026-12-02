# frozen_string_literal: true

require "test_helper"

# A run stopped in the database before its step began (a child whose row was cancelled while its start was in flight)
# reaches the guarded activities with the production code. The execution must end as a cancelled run does: it completes, the
# step stays cancelled, and nobody is told the run failed or completed.
module Workflows
  class WorkflowExecutionWorkflowV2StoppedRunTest < ActiveSupport::TestCase
    STOPS = {
      "cancelled" => { state: "cancelled", stop_requested_at: Time.current },
      "stop requested" => { stop_requested_at: Time.current }
    }.freeze

    STOPS.each do |stop, columns|
      %w[agent approval wait].each do |kind|
        test "a #{stop} run before its #{kind} step began ends stopped without a failure entry" do
          assert_stopped_run(kind, stop, columns)
        end
      end

      test "a #{stop} run keeps its cancelled step when the step says to skip on failure" do
        assert_stopped_run("agent", stop, columns, on_failure: "skip")
      end
    end

    test "a For each item run stopped before its step began ends cancelled and leaves the node's step alone" do
      company = create(:company)
      user = create(:user, company: company)
      project = create(:project, company: company, owner: user)
      create(:agent_credential, user: user, company: company)
      inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ]
      body = create(:workflow, scope: project, name: "Per item", config: { "inputs" => inputs })
      parent = create(:workflow, scope: project, name: "Parent")
      config = { "workflow_id" => body.id, "for_each" => { "items" => { "context" => "input.list" }, "max_parallel" => 2 } }
      step, node = with_feature(:workflow_action_steps, true, company: company) do
        with_feature(:workflow_control_nodes, true, company: company) do
          [ create(:step, workflow: body, name: "Only", position: 1),
            create(:step, workflow: parent, name: "Each", position: 1, kind: "run_workflow", agent: nil, kind_config: config) ]
        end
      end
      parent_run = WorkflowService.enqueue(workflow: parent, project: project, user: user, source: :web)
      node_run = parent_run.step_runs.find_by!(step: node)
      item_run = WorkflowService.enqueue(workflow: body, project: project, user: user, source: :parent_step, parent_step_run: node_run,
                                         item_index: 0, item_key: "a", inputs: { "item" => { "id" => "a" } })
      assert item_run.persisted?, item_run.errors.full_messages.to_sentence
      item_run.update_columns(state: "cancelled", stop_requested_at: Time.current)
      scenario = TemporalHistories::Scenario.new(name: "stopped_for_each_item", workflow: WorkflowExecutionWorkflowV2,
        input: { "workflow_run_id" => item_run.id }, activities: TemporalHistories.real_activities)

      outcome, = TemporalHistories.run(scenario)

      assert_equal :completed, outcome
      assert_equal "cancelled", item_run.reload.state
      assert_equal "cancelled", item_run.step_runs.find_by!(step: step).state
      assert_equal "pending", node_run.reload.state
      assert_equal 0, parent_run.reload.step_runs.where(state: "failed").count
    end

    private

    def assert_stopped_run(kind, stop, columns, on_failure: nil)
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
          attributes[:on_failure] = on_failure if on_failure
          create(:step, workflow: workflow, name: "Only", position: 1, kind: kind, **attributes)
        end
      end
      run = WorkflowService.enqueue(workflow: workflow, project: project, user: user, source: :web)
      run.update_columns(columns.merge(board_task_id: task.id))
      scenario = TemporalHistories::Scenario.new(name: "stopped_#{kind}_#{stop.tr(' ', '_')}_#{on_failure}", workflow: WorkflowExecutionWorkflowV2,
        input: { "workflow_run_id" => run.id }, activities: TemporalHistories.real_activities)

      outcome, = TemporalHistories.run(scenario)

      assert_equal :completed, outcome
      assert_equal "cancelled", run.reload.state if stop == "cancelled"
      assert_not_equal "failed", run.state
      assert_equal "cancelled", run.step_runs.find_by!(step: step).state
      assert_empty BoardActivity.where(board_task: task, event_type: :workflow_failed)
      assert_empty BoardActivity.where(board_task: task, event_type: :workflow_completed) if stop == "cancelled"
    end
  end
end
