# frozen_string_literal: true

require "test_helper"

class TriggerEngineScheduleContextTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company)
    create(:agent_credential, user: @user, company: @company)
    @workflow = create(:workflow, scope: @project)
    create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
  end

  def fire(event_type, data: {}, **attributes)
    binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user, event_type: event_type, **attributes)
    event = TriggerEngine.record_event(event_type: event_type, source: "test:#{binding.id}", subject: binding.id,
                                       data: data, project: @project, relay_state: "dispatched")
    TriggerEngine.fire_for_binding(binding: binding, event: event, actor: @user)
  end

  test "a schedule fire starts a run whose shared_context has fired_at and period" do
    run = fire("schedule.fired", data: { "fired_at" => "2026-11-28T08:00:00Z" },
                                 schedule_config: { "cron" => "0 9 * * 6", "timezone" => "Europe/Madrid" })

    assert_predicate run, :persisted?
    assert_equal "2026-11-28T09:00:00+01:00", run.shared_context["fired_at"]
    assert_equal "2026-11-16", run.shared_context.dig("period", "last_week_start")
    assert_equal "2026-11-22", run.shared_context.dig("period", "last_week_end")
  end

  test "a non-schedule trigger gets no schedule keys" do
    run = fire("webhook.received")

    assert_predicate run, :persisted?
    assert_not run.shared_context.key?("period")
    assert_not run.shared_context.key?("fired_at")
  end
end
