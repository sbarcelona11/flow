# frozen_string_literal: true

# Applies the builder's whole-workflow payload (Api::V1::Projects::Workflows::
# AggregatesController). Checked up front, before anything is written, for what
# the step-by-step validations would only catch half-way through: a dependency
# on a step that is not in the payload, or two steps under one key.
class WorkflowAggregateSave
  class Invalid < StandardError; end

  def initialize(workflow, payload)
    @workflow = workflow
    @payload = payload.deep_stringify_keys
    @steps = Array(@payload["steps"])
  end

  def validate!
    keys = @steps.map { |s| (s["key"].presence || s["id"]).to_s }
    raise Invalid, "Every step needs an id or a key" if keys.any?(&:blank?)
    raise Invalid, "Two steps share the key #{keys.tally.find { |_, n| n > 1 }.first}" if keys.uniq.size != keys.size

    live = @workflow.steps.not_deleted.pluck(:id).to_set
    stale = @steps.filter_map { |s| s["id"].presence&.to_i }.reject { |id| live.include?(id) }
    raise Invalid, "Steps #{stale.join(', ')} are no longer in this workflow — reload" if stale.any?

    @steps.each do |step|
      unknown = Array(step["depends_on_step_ids"]).map(&:to_s) - keys
      raise Invalid, "#{step['name']} depends on a step that is not in the workflow" if unknown.any?
      branches = step["branch_dependencies"]
      raise Invalid, "#{step['name']} has branch edges that are not an object of step id to then or else" unless branches.nil? || branches.is_a?(Hash)

      loose = Hash(branches).keys.map(&:to_s) - keys
      raise Invalid, "#{step['name']} has a branch edge from a step that is not in the workflow" if loose.any?
      unbound = Modules::PortBindings.output_step_refs(step["port_bindings"]).map(&:to_s) - keys
      raise Invalid, "#{step['name']} binds a port to a step that is not in the workflow" if unbound.any?

      config = step["kind_config"]
      inputs = config["inputs"] if step["kind"] == "run_workflow" && config.is_a?(Hash)
      loose_inputs = Modules::PortBindings.output_step_refs(inputs).map(&:to_s) - keys
      raise Invalid, "#{step['name']} binds an input to a step that is not in the workflow" if loose_inputs.any?

      items = Workflows::ForEach.output_step_refs(config.slice("for_each")) if step["kind"] == "run_workflow" && config.is_a?(Hash)
      raise Invalid, "#{step['name']} repeats over a list from a step that is not in the workflow" if items.to_a.map(&:to_s).difference(keys).any?
    end
    if @payload.key?("runner_id") && (error = Runners::Interface.workflow_selection_error(@workflow, @payload["runner_id"]))
      raise Invalid, error
    end
    self
  end

  def apply!
    @workflow.assign_attributes(@payload.slice("name", "description"))
    @workflow.runner_id = @payload["runner_id"].presence if @payload.key?("runner_id")
    @workflow.budget_cents = @payload["budget_cents"] if @payload.key?("budget_cents")
    @workflow.merge_config(@payload["config"]) if @payload.key?("config")
    @workflow.save!
    WorkflowStepSync.new(@workflow, @steps, refuse_unknown: %w[integration_ids]).sync!
  end
end
