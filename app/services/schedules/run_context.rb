# frozen_string_literal: true

module Schedules
  # The date and period a scheduled run carries in its shared context, in the trigger's own time zone: weeks are ISO
  # (Monday first), ranges are inclusive ISO dates, and "last" is the previous complete week or month.
  module RunContext
    ZONE_FALLBACK = "UTC"

    module_function

    def call(event, trigger_binding)
      return {} unless trigger_binding && event.event_type == TriggerBinding::SCHEDULE_EVENT_TYPE

      fired = fired_at(event).in_time_zone(zone_for(trigger_binding))
      { "fired_at" => fired.iso8601, "period" => period(fired.to_date) }
    end

    # A person starting a scheduled workflow by hand gets the period it would have if it fired now, so a
    # report reads the same keys either way. Nothing when the schedule is ambiguous (none or several).
    def manual(workflow, now: Time.current)
      schedule = manual_schedule(workflow)
      return {} unless schedule

      fired = now.in_time_zone(zone_for(schedule))
      { "fired_at" => fired.iso8601, "period" => period(fired.to_date) }
    end

    # The one schedule a manual run takes its zone from, enabled or not; nil when there are none or several.
    # The Start node's listing (Triggers::OutputCatalog) asks the same question, so they cannot disagree.
    def manual_schedule(workflow)
      schedules = (workflow.draft_of || workflow).trigger_bindings.select(&:schedule?)
      schedules.first if schedules.one?
    end

    def period(day)
      week = day.beginning_of_week(:monday)
      month = day.beginning_of_month
      last_week = week - 7
      last_month = month - 1
      prior_month = last_month.beginning_of_month - 1
      {
        "day" => day, "week_start" => week, "week_end" => week + 6,
        "last_week_start" => last_week, "last_week_end" => week - 1,
        "month_start" => month, "month_end" => day.end_of_month,
        "last_month_start" => last_month.beginning_of_month, "last_month_end" => last_month,
        "prior_month_start" => prior_month.beginning_of_month, "prior_month_end" => prior_month
      }.transform_values(&:iso8601)
    end

    def zone_for(trigger_binding)
      name = trigger_binding.schedule_config.to_h.stringify_keys["timezone"].to_s
      ActiveSupport::TimeZone[name] || ActiveSupport::TimeZone[ZONE_FALLBACK]
    end

    def fired_at(event)
      Time.iso8601(event.data.to_h["fired_at"].to_s)
    rescue ArgumentError
      event.created_at || Time.current
    end
  end
end
