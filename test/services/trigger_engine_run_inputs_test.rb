# frozen_string_literal: true

require "test_helper"

class TriggerEngineRunInputsTest < ActiveSupport::TestCase
  INPUTS = [ { "name" => "since", "label" => "Since", "type" => "aixle/date@1", "required" => true },
             { "name" => "region", "label" => "Region", "type" => "aixle/string@1", "required" => true, "default" => "EU" } ].freeze

  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company)
    create(:agent_credential, user: @user, company: @company)
  end

  def fire(workflow)
    binding = create(:trigger_binding, project: @project, workflow: workflow, created_by: @user, event_type: "schedule.fired",
                                       schedule_config: { "cron" => "0 9 * * 6", "timezone" => "Europe/Madrid" })
    event = TriggerEngine.record_event(event_type: "schedule.fired", source: "test:#{binding.id}", subject: binding.id,
                                       data: { "fired_at" => "2026-11-28T08:00:00Z" }, project: @project, relay_state: "dispatched")
    TriggerEngine.fire_for_binding(binding: binding, event: event, actor: @user)
  end

  def workflow_with(inputs)
    workflow = create(:workflow, scope: @project, config: { "inputs" => inputs })
    create(:step, workflow: workflow, position: 1, allow_non_interactive: true)
    create(:step, workflow: workflow, position: 2, allow_non_interactive: true)
    workflow
  end

  test "a schedule fire without a required value fails visibly" do
    TemporalWorkflowRegistry.expects(:start_workflow_execution).never
    run = fire(workflow_with(INPUTS))

    assert_predicate run, :persisted?
    assert_equal "missing_input", run.failure_reason
    assert_predicate run.reload, :failed?
    message = "The run has no value for Since (input.since): it is required and has no default."
    assert_equal [ message ], run.step_runs.map(&:error_message).uniq
    assert run.step_runs.all?(&:failed?)
  end

  test "the board card shows the failure comment" do
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    workflow = workflow_with(INPUTS)
    run = WorkflowService.enqueue(workflow: workflow, project: @project, user: @user, source: :trigger, task: task)
    WorkflowService.dispatch!(run)

    assert_match(/input\.since/, task.task_comments.last.body)
  end

  test "a schedule fire uses the defaults" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    run = fire(workflow_with([ INPUTS.last, { "name" => "limit", "label" => "Limit", "type" => "aixle/integer@1", "required" => false, "default" => 5 } ]))

    assert_predicate run, :persisted?
    assert_nil run.failure_reason
    assert_equal({ "region" => "EU", "limit" => 5 }, run.shared_context["input"])
  end

  test "a schedule fire stores the same values a form start would" do
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    workflow = workflow_with([ { "name" => "flag", "label" => "Flag", "type" => "aixle/boolean@1", "required" => false, "default" => "false" },
                               { "name" => "n", "label" => "N", "type" => "aixle/number@1", "required" => false, "default" => "12" } ])
    form = WorkflowService.enqueue(workflow: workflow, project: @project, user: @user, source: :web, inputs: {})

    assert_equal form.shared_context["input"], fire(workflow).shared_context["input"]
    assert_equal({ "flag" => false, "n" => 12 }, form.shared_context["input"])
  end
end
