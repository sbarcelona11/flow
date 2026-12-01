# frozen_string_literal: true

module Actions
  module PortableTargets
    NAMES = { "transform" => "Transform data", "http_request" => "Read a URL", "condition" => "Condition" }.freeze

    INPUT_READ = /\{\{context:input\./

    module_function

    def reads_run_inputs?(step)
      texts = [ step.instructions.to_s, step.kind_config.to_json, step.port_bindings.to_json ]
      texts.concat(step.sub_steps.active.map { |sub_step| sub_step.instructions.to_s }) if step.respond_to?(:sub_steps)
      texts.any? { |text| text.match?(INPUT_READ) } || step.port_bindings.to_h.values.any? { |source| source.is_a?(Hash) && source["context"].to_s.start_with?("input.") }
    end

    def input_refusal(step, into: "package")
      "steps that read run inputs can't be put in a #{into} yet" if reads_run_inputs?(step)
    end

    def branch_refusal(step)
      "runs on a branch of a Condition, which a package or a block can't hold yet" if step.branch_dependencies.present?
    end

    def refusal(kind_config)
      name = NAMES[kind_config.to_h["target"]]
      "#{name} steps can't be put in a package or a block yet." if name
    end

    # A step of a kind a package or a block can't hold yet: Run a workflow names a workflow and step ids of its own project.
    def kind_refusal(step)
      "Run a workflow steps can't be put in a package or a block yet." if step.kind_run_workflow?
    end
  end
end
