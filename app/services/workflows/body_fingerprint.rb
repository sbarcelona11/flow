# frozen_string_literal: true

module Workflows
  # What a workflow does, as one digest: its steps (kind, settings, instructions, agent, dependencies, bindings, inputs and
  # outputs), its run inputs and its linked settings. Names, descriptions, budgets, positions and canvas positions are left
  # out (a step's name stays when it has no instructions, because it is then the prompt), and so is the version number: moving a node, renaming the workflow, or saving it again without a change does not
  # make a For each run its finished items a second time, while a change of behaviour does.
  module BodyFingerprint
    WORKFLOW_IGNORED = %w[name description budget_cents].freeze
    STEP_IGNORED = %w[name position canvas_position budget_cents].freeze
    SUB_STEP_IGNORED = %w[position].freeze

    module_function

    def of(body)
      snapshot = Versions::Snapshot.dump(body).except(*WORKFLOW_IGNORED)
      snapshot["steps"] = Array(snapshot["steps"]).map do |step|
        ignored = step["instructions"].to_s.strip.empty? ? STEP_IGNORED - %w[name] : STEP_IGNORED
        step.except(*ignored).merge("sub_steps" => Array(step["sub_steps"]).map { |sub| sub.except(*SUB_STEP_IGNORED) })
      end
      Digest::SHA256.hexdigest(canonical(snapshot).to_json)
    end

    def canonical(value)
      case value
      when Hash then value.sort_by { |key, _| key.to_s }.map { |key, inner| [ key.to_s, canonical(inner) ] }
      when Array then value.map { |inner| canonical(inner) }
      else value
      end
    end

    private_class_method :canonical
  end
end
