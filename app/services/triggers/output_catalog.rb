# frozen_string_literal: true

module Triggers
  # What each kind of trigger puts into a run's context, as the Start node of the canvas lists it. A static
  # declaration: the values themselves are built per run (Schedules::RunContext, Webhooks::TriggerSupport).
  module OutputCatalog
    Output = Data.define(:key, :type, :label, :triggers)

    DATE = Modules::PortTypes::DATE
    DATETIME = Modules::PortTypes::DATETIME
    RECORD = Modules::PortTypes::RECORD

    SCHEDULE = [
      [ "fired_at", DATETIME, "When the schedule fired" ],
      [ "period.day", DATE, "The day it fired" ],
      [ "period.week_start", DATE, "Start of this week (Monday)" ],
      [ "period.week_end", DATE, "End of this week (Sunday)" ],
      [ "period.last_week_start", DATE, "Start of last week (Monday)" ],
      [ "period.last_week_end", DATE, "End of last week (Sunday)" ],
      [ "period.month_start", DATE, "Start of this month" ],
      [ "period.month_end", DATE, "End of this month" ],
      [ "period.last_month_start", DATE, "Start of last month" ],
      [ "period.last_month_end", DATE, "End of last month" ]
    ].freeze

    WEBHOOK = [ [ "webhook.payload", RECORD, "The request body (untrusted)" ] ].freeze

    UNTYPED_PREFIXES = [ "webhook.payload." ].freeze

    module_function

    def for_workflow(workflow)
      bindings = workflow.trigger_bindings.to_a
      kinds = { "schedule" => bindings.any?(&:schedule?), "webhook" => bindings.any?(&:webhook?) }
      declarations = { "schedule" => SCHEDULE, "webhook" => WEBHOOK }
      rows = declarations.select { |kind, _| kinds[kind] }.flat_map { |kind, list| list.map { |row| [ kind, *row ] } }
      rows.group_by { |_, key, type, label| [ key, type, label ] }.map do |(key, type, label), group|
        Output.new(key: key, type: type, label: label, triggers: group.map(&:first).uniq.sort)
      end
    end

    def keys_for(workflow) = for_workflow(workflow).to_set(&:key)

    def type_of(key)
      return nil if UNTYPED_PREFIXES.any? { |prefix| key.to_s.start_with?(prefix) }

      (SCHEDULE + WEBHOOK).find { |name, _, _| name == key.to_s }&.[](1)
    end

    # The keywords DataFlow::Check takes so a `context` binding is checked against what the workflow's triggers provide.
    def check_options(workflow)
      outputs = for_workflow(workflow)
      { context_keys: outputs.to_set(&:key), context_types: outputs.to_h { |output| [ output.key, output.type ] } }
    end
  end
end
