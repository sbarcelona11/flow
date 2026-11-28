# frozen_string_literal: true

require "test_helper"

class TriggerEngineScheduleContextTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @project = create(:project, owner: @user, company: @user.companies.first)
    @workflow = create(:workflow, scope: @project)
  end

  def fire(event_type, **attributes)
    binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user, event_type: event_type, **attributes)
    event = TriggerEngine.record_event(event_type: event_type, source: "test:#{binding.id}", subject: binding.id,
                                       data: { "fired_at" => Time.current.iso8601 }, project: @project, relay_state: "dispatched")
    captured = nil
    WorkflowService.expects(:enqueue).with { |**kwargs| captured = kwargs[:shared_context] }.once.returns(build(:workflow_run))
    TriggerEngine.fire_for_binding(binding: binding, event: event, actor: @user)
    captured
  end

  test "a schedule fire starts a run whose shared_context has fired_at and period" do
    travel_to Time.utc(2026, 11, 28, 9, 0) do
      context = fire("schedule.fired", schedule_config: { "cron" => "0 9 * * 6", "timezone" => "Europe/Madrid" })

      assert_equal "2026-11-28T10:00:00+01:00", context["fired_at"]
      assert_equal "2026-11-16", context.dig("period", "last_week_start")
      assert_equal "2026-11-22", context.dig("period", "last_week_end")
    end
  end

  test "a non-schedule trigger gets no schedule keys" do
    context = fire("webhook.received")

    assert_not context.key?("period")
    assert_not context.key?("fired_at")
  end
end
