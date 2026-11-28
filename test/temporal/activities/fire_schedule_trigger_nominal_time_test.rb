# frozen_string_literal: true

require "test_helper"

module Activities
  module Workflow
    # A tick's period comes from the time the schedule meant to fire, which the schedule appends to the workflow id,
    # not from when the activity got to run.
    class FireScheduleTriggerNominalTimeTest < ActiveSupport::TestCase
      setup do
        @user = create(:user, :with_company)
        @project = create(:project, owner: @user, company: @user.companies.first)
        @workflow = create(:workflow, scope: @project)
        @binding = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user,
          event_type: "schedule.fired", schedule_config: { "cron" => "59 23 * * 0", "timezone" => "Europe/Madrid" })
        WorkflowService.stubs(:enqueue).returns(build(:workflow_run))
      end

      def fire(tick_id)
        info = Temporalio::Testing::ActivityEnvironment.default_info.with(workflow_id: tick_id)
        env = Temporalio::Testing::ActivityEnvironment.new(info: info, activity_executors: TemporalActivityHelper::EXECUTORS)
        env.run(FireScheduleTriggerActivity, Hashie::Mash.new(trigger_binding_id: @binding.id))
        TriggerEvent.find_by!(dedup_key: "schedule_tick:#{tick_id}")
      end

      test "a tick executed hours late still reports the period it was scheduled in" do
        travel_to Time.utc(2026, 11, 30, 1, 0) do # Monday 02:00 in Madrid
          event = fire("schedule-#{@binding.id}-run-2026-11-29T22:59:00Z") # Sunday 23:59 in Madrid
          ctx = Schedules::RunContext.call(event, @binding)

          assert_equal "2026-11-29T23:59:00+01:00", ctx["fired_at"]
          assert_equal %w[2026-11-29 2026-11-23 2026-11-29 2026-11-16 2026-11-22 2026-11-01 2026-11-30 2026-10-01 2026-10-31],
                       ctx["period"].values_at(*%w[day week_start week_end last_week_start last_week_end month_start month_end last_month_start last_month_end])
        end
      end

      test "an end-of-month tick executed in the next month stays in its month" do
        travel_to Time.utc(2026, 12, 1, 0, 30) do
          event = fire("schedule-#{@binding.id}-run-2026-11-30T22:30:00Z") # 23:30 on the 30th in Madrid
          ctx = Schedules::RunContext.call(event, @binding)

          assert_equal "2026-11-30", ctx.dig("period", "day")
          assert_equal "2026-11-30", ctx.dig("period", "month_end")
        end
      end

      test "a retry of the same tick keeps the first attempt's time" do
        tick = "schedule-#{@binding.id}-run-2026-11-29T22:59:00Z"
        first = travel_to(Time.utc(2026, 11, 30, 1, 0)) { fire(tick) }
        second = travel_to(Time.utc(2026, 11, 30, 5, 0)) { fire(tick) }

        assert_equal first.id, second.id
        assert_equal "2026-11-29T22:59:00Z", second.data["fired_at"]
      end

      test "without a nominal time in the id the wall clock is used" do
        travel_to Time.utc(2026, 11, 30, 1, 0) do
          assert_equal "2026-11-30T01:00:00Z", fire("test").data["fired_at"]
        end
      end
    end
  end
end
