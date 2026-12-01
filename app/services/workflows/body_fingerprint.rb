# frozen_string_literal: true

module Workflows
  # What a workflow does, as one digest: its steps (kind, settings, instructions, agent, dependencies, bindings, inputs and
  # outputs), its run inputs and its linked settings.
  #
  # Left out, so that a cosmetic save does not make a For each run its finished items again: the version number, the
  # workflow's name, description and budget, and each step's position, canvas position and budget. A step's name stays
  # when it has no instructions (it is then the prompt), and sub-step names stay.
  #
  # Known limit: a step name rendered inside another step's instructions is not tracked, so renaming a referenced step
  # can reuse an item that ran under the old text. That is a stale reuse, never a second report.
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
