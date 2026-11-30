# frozen_string_literal: true

require "test_helper"

class WorkflowServiceManualPeriodTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company)
    create(:agent_credential, user: @user, company: @company)
    @workflow = create(:workflow, scope: @project)
    create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    TemporalService.stubs(:workflow_open?).returns(false)
    @schedule = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user, event_type: "schedule.fired",
                                         schedule_config: { "cron" => "0 7 1 * *", "timezone" => "Europe/Madrid" })
  end

  def enqueue(source: :web, **args)
    WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: source, **args)
  end

  test "a web run gets the period, a trigger fire keeps its own" do
    travel_to Time.utc(2026, 12, 15, 10) do
      assert_equal "2026-11-01", enqueue.shared_context.dig("period", "last_month_start")
      assert_equal "2026-11-01", enqueue(source: :mcp).shared_context.dig("period", "last_month_start")

      event = TriggerEngine.record_event(event_type: "schedule.fired", source: "test:#{@schedule.id}", subject: @schedule.id,
                                         data: { "fired_at" => "2026-10-01T05:00:00Z" }, project: @project, relay_state: "dispatched")
      run = TriggerEngine.fire_for_binding(binding: @schedule, event: event, actor: @user)

      expected = Schedules::RunContext.call(event, @schedule)
      assert_equal expected["period"], run.shared_context["period"]
      assert_equal "2026-09-01", run.shared_context.dig("period", "last_month_start")
    end
  end

  test "a board card's Run button gets the period" do
    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    column_binding = ColumnWorkflowBinding.create!(board_column: column, workflow: @workflow, trigger_mode: :manual, cooldown_seconds: 0)
    task = create(:board_task, board: board, board_column: column)

    travel_to Time.utc(2026, 12, 15, 10) do
      run = TaskService.trigger_workflow(task: task, binding: column_binding, actor: @user)

      assert_predicate run, :persisted?
      assert_equal "2026-11-01", run.shared_context.dig("period", "last_month_start")
      assert_equal "2026-12-15T11:00:00+01:00", run.shared_context["fired_at"]
    end
  end

  test "a workflow without a schedule gets no period on a web run" do
    @schedule.destroy!

    assert_not enqueue.shared_context.key?("period")
  end

  test "a retry keeps its period" do
    original = travel_to(Time.utc(2026, 10, 15, 10)) { WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web) }
    original.update_columns(state: "failed")
    step_run = original.step_runs.first
    step_run.update_columns(state: "failed")

    result = travel_to(Time.utc(2026, 12, 15, 10)) { WorkflowService.retry_step(step_run: step_run, confirm_resend: true) }

    assert result[:ok], result[:error]
    assert_equal "2026-09-01", original.shared_context.dig("period", "last_month_start")
    assert_equal original.shared_context["period"], result[:run].shared_context["period"]
    assert_equal original.shared_context["fired_at"], result[:run].shared_context["fired_at"]
  end

  test "a retry of a run that had no period does not gain one" do
    @schedule.destroy!
    original = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web)
    original.update_columns(state: "failed")
    original.step_runs.first.update_columns(state: "failed")
    step_run = StepRun.find_by!(workflow_run_id: original.id)
    create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user, event_type: "schedule.fired",
                             schedule_config: { "cron" => "0 7 1 * *" })

    result = WorkflowService.retry_step(step_run: step_run, confirm_resend: true)

    assert result[:ok], result[:error]
    assert_not result[:run].shared_context.key?("period")
  end

  test "a caller's own period wins" do
    run = enqueue(shared_context: { "period" => { "last_month_start" => "2020-01-01" } })

    assert_equal({ "last_month_start" => "2020-01-01" }, run.shared_context["period"])
  end
end
