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
      [ "period.last_month_end", DATE, "End of last month" ],
      [ "period.prior_month_start", DATE, "Start of the month before last" ],
      [ "period.prior_month_end", DATE, "End of the month before last" ]
    ].freeze

    WEBHOOK = [ [ "webhook.payload", RECORD, "The request body (untrusted)" ] ].freeze

    UNTYPED_PREFIXES = [ "webhook.payload." ].freeze

    # Keys that hold a whole record, so a binding may read a field inside them.
    RECORD_KEYS = (SCHEDULE + WEBHOOK).filter_map { |key, type, _| key if type == RECORD }.freeze

    module_function

    # A draft has no triggers of its own: the live workflow it was copied from keeps running them. Only enabled
    # triggers provide anything when they fire; a single schedule, enabled or not, also gives a manual run its period.
    def for_workflow(workflow, config: nil)
      trigger_outputs(workflow) + input_outputs(workflow, config)
    end

    def trigger_outputs(workflow)
      all = (workflow.draft_of || workflow).trigger_bindings.to_a
      bindings = all.select(&:enabled?)
      kinds = { "schedule" => bindings.any?(&:schedule?), "webhook" => bindings.any?(&:webhook?) }
      declarations = { "schedule" => SCHEDULE, "webhook" => WEBHOOK }
      rows = declarations.select { |kind, _| kinds[kind] }.flat_map { |kind, list| list.map { |row| [ kind, *row ] } }
      rows += SCHEDULE.map { |row| [ "manual", *row ] } if Schedules::RunContext.manual_schedule(workflow)
      rows.group_by { |_, key, type, label| [ key, type, label ] }.map do |(key, type, label), group|
        Output.new(key: key, type: type, label: label, triggers: group.map(&:first).uniq.sort)
      end
    end

    def input_outputs(workflow, config)
      Workflows::RunInputs.declared(config || workflow.linked_config).map do |input|
        Output.new(key: "input.#{input.name}", type: input.type, label: input.label, triggers: [ "manual" ])
      end
    end

    def keys_for(workflow, config: nil) = for_workflow(workflow, config: config).to_set(&:key)

    def type_of(key)
      return nil if UNTYPED_PREFIXES.any? { |prefix| key.to_s.start_with?(prefix) }

      (SCHEDULE + WEBHOOK).find { |name, _, _| name == key.to_s }&.[](1)
    end

    # The keywords DataFlow::Check takes so a `context` binding is checked against what the workflow's triggers provide.
    def check_options(workflow, config: nil)
      input_types = input_outputs(workflow, config).to_h { |output| [ output.key, output.type ] }
      { context_keys: keys_for(workflow, config: config),
        context_types: (SCHEDULE + WEBHOOK).to_h { |key, type, _| [ key, type ] }.merge(input_types) }
    end
  end
end
