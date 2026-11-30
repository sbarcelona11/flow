# frozen_string_literal: true

module Templates
  # What format version 2 adds to a package and the JSON Schema cannot say: a canvas workflow's port bindings read
  # only what the workflow itself provides, the steps of one block instance agree, the block is one the install can
  # resolve, and the placeholders and run inputs a template leaves for the installer are well formed.
  # Takes the package's string-keyed definition; returns messages in the validator's wording.
  class V2Checks
    PLACEHOLDER_KEYS = %w[label required].freeze
    PLACEHOLDER_LABEL = (1..80)
    WEBHOOK_PREFIX = "webhook.payload."

    Context = Data.define(:keys, :workflow, :steps, :graph)

    def self.errors(package) = new(package).errors

    def initialize(package)
      @package = package
    end

    def errors
      @package.section("workflows").flat_map { |workflow| workflow_errors(workflow) }
    end

    private

    def workflow_errors(workflow)
      steps = workflow["steps"].index_by { |step| step["key"] }
      graph = DataFlow::Graph.new(steps.transform_values { |step| Array(step["depends_on"]) })
      context = Context.new(provided_keys(workflow), workflow, steps, graph)
      found = run_input_errors(workflow)
      found.concat(instance_errors(workflow))
      workflow["steps"].each do |step|
        label = "workflow #{workflow['key']} step #{step['key']}"
        found.concat(composite_errors(step, label))
        found.concat(binding_errors(step, label, context))
        found.concat(placeholder_errors(step, label))
        found.concat(http_request_errors(step, label))
      end
      found
    end

    def provided_keys(workflow)
      keys = []
      keys.concat(Triggers::OutputCatalog::SCHEDULE.map(&:first)) if trigger?(workflow, "schedule")
      keys.concat(Triggers::OutputCatalog::WEBHOOK.map(&:first)) if trigger?(workflow, "webhook")
      keys.concat(Array(workflow["run_inputs"]).map { |input| "input.#{input['name']}" })
      keys
    end

    def trigger?(workflow, kind)
      @package.section("triggers").any? { |trigger| trigger["workflow"] == workflow["key"] && trigger["kind"] == kind }
    end

    def run_input_errors(workflow)
      return [] unless workflow.key?("run_inputs")

      Workflows::RunInputs.declaration_errors(workflow["run_inputs"]).map { |message| "workflow #{workflow['key']} run_inputs: #{message}" }
    end

    def instance_errors(workflow)
      workflow["steps"].select { |step| step["composite"] }.group_by { |step| step.dig("composite", "instance") }.filter_map do |instance, members|
        next if members.map { |step| step["port_bindings"] }.uniq.size == 1

        "workflow #{workflow['key']} instance #{instance}: #{Modules::PortBindings::SHARED_MESSAGE}"
      end
    end

    def composite_errors(step, label)
      ref = step.dig("composite", "ref")
      return [] if ref.nil? || manifest_for(ref) || required_package_block?(ref)

      [ "#{label} composite: block #{ref} is neither built in nor in this package" ]
    end

    # A block an installed package brought: the exporter keeps its ref and requires that package, and the installer
    # resolves it from the install's dependencies. Its manifest isn't here, so its ports can't be checked.
    def required_package_block?(ref)
      namespace = Modules::Manifest.split_ref(ref)&.first
      namespace && namespace != Modules::Registry::BUILTIN_NAMESPACE && @package.dependencies.any? && !in_this_package?(ref)
    end

    def in_this_package?(ref) = @package.modules.any? { |entry| entry["ref"] == ref }

    def manifest_for(ref)
      return Modules::BuiltinBlocks.find(ref) if Modules::Manifest.split_ref(ref)&.first == Modules::Registry::BUILTIN_NAMESPACE

      entry = @package.modules.find { |candidate| candidate["ref"] == ref && candidate["kind"] == "block" }
      entry && @package.module_manifest(entry)
    rescue Modules::Manifest::Invalid
      nil
    end

    def binding_errors(step, label, context)
      return [] unless step.key?("port_bindings")

      map = step["port_bindings"]
      return [ "#{label} port_bindings: #{Modules::PortBindings::ORPHAN_MESSAGE}" ] if step["composite"].nil?

      shape = Modules::PortBindings.errors(map, package: true)
      found = shape.map { |message| "#{label} port_bindings: #{message}" }
      return found if shape.any?

      found.concat(unknown_port_errors(step, label, map))
      map.each { |port, binding| found.concat(source_errors(label, step["key"], port, binding, context)) }
      found
    end

    def unknown_port_errors(step, label, map)
      ref = step.dig("composite", "ref")
      manifest = manifest_for(ref) or return []
      ports = manifest.ports.to_h["in"].to_h
      (map.keys - ports.keys).map { |port| "#{label} port_bindings: #{ref} has no input port #{port}" }
    end

    def source_errors(label, step_key, port, binding, context)
      if binding["output"]
        output_errors(label, step_key, port, binding, context)
      elsif binding["context"]
        key = binding["context"]
        return [] if context.keys.include?(key) || (trigger?(context.workflow, "webhook") && key.start_with?(WEBHOOK_PREFIX))

        [ "#{label} port_bindings: #{port} reads #{key}, which neither a trigger of this workflow nor a run input provides" ]
      else
        []
      end
    end

    def output_errors(label, step_key, port, binding, context)
      producer = binding.dig("output", "step")
      return [ "#{label} port_bindings: #{port} reads step #{producer}, which is not a step of this workflow" ] unless context.steps.key?(producer)

      return [] if binding["creates_dependency"] == true || context.graph.upstream(step_key).include?(producer)

      [ "#{label} port_bindings: #{port} reads step #{producer}, which does not run before it" ]
    end

    def placeholder_errors(step, label)
      config = step["kind_config"]
      return [] unless config.is_a?(Hash) && config.key?("reviewer_placeholder")
      return [ "#{label}: reviewer_placeholder belongs to an approval" ] unless step["kind"] == "approval"

      placeholder = config["reviewer_placeholder"]
      return [ "#{label}: reviewer_placeholder must be an object with #{PLACEHOLDER_KEYS.join(' and ')}" ] unless placeholder.is_a?(Hash) && placeholder.keys.sort == PLACEHOLDER_KEYS

      found = []
      text = placeholder["label"]
      unless text.is_a?(String) && PLACEHOLDER_LABEL.cover?(text.strip.length)
        found << "#{label}: reviewer_placeholder label must be #{PLACEHOLDER_LABEL.min} to #{PLACEHOLDER_LABEL.max} characters"
      end
      found << "#{label}: reviewer_placeholder required must be true or false" unless [ true, false ].include?(placeholder["required"])
      found
    end

    def http_request_errors(step, label)
      config = step["kind_config"]
      return [] unless step["kind"] == "action" && config.is_a?(Hash) && config["target"] == "http_request"

      shape = Egress::RequestCheck.shape_errors(config) - [ Egress::RequestCheck::URL_MESSAGE ]
      found = shape.map { |message| "#{label}: #{message}" }
      return found if Egress::RequestCheck.declared_host(config.dig("arguments", "url"))

      found << "#{label}: #{Actions::PortableTargets::NAMES.fetch('http_request')} in a package must use an https URL with a host"
    end
  end
end
