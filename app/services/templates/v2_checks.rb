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
      @package.section("workflows").flat_map { |workflow| workflow_errors(workflow) } + run_workflow_graph_errors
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
        found.concat(branch_errors(step, label, steps))
        found.concat(run_workflow_errors(step, label, context))
      end
      found
    end

    # A branch edge names a Condition of the same workflow by step key, and the step runs after it.
    def branch_errors(step, label, steps)
      edges = step["branch_dependencies"]
      return [] unless edges.is_a?(Hash)

      edges.keys.flat_map do |key|
        if steps[key]&.dig("kind_config", "target") != "condition" || steps[key]["kind"] != "action"
          [ "#{label} branch_dependencies: #{key} is not a Condition of this workflow" ]
        elsif Array(step["depends_on"]).exclude?(key)
          [ "#{label} branch_dependencies: #{key} must also be in depends_on" ]
        else
          []
        end
      end
    end

    def run_workflow_errors(step, label, context)
      return [] unless step["kind"] == "run_workflow"

      config = step["kind_config"].to_h
      body = workflows_by_key[config["workflow"]]
      return [ "#{label}: runs workflow #{config['workflow']}, which is not in this package" ] unless body

      found = []
      inputs = config["inputs"].to_h
      shape = Modules::PortBindings.errors(inputs, package: true)
      found.concat(shape.map { |message| "#{label} inputs: #{message}" })
      found.concat(run_input_binding_errors(label, step, body, inputs, context)) if shape.empty?
      found.concat(collect_errors(label, body, config["collect"]))
      found
    end

    def run_input_binding_errors(label, step, body, inputs, context)
      declared = Array(body["run_inputs"])
      found = (inputs.keys - declared.pluck("name")).map { |name| "#{label} inputs: #{body['name']} has no run input named #{name}" }
      declared.each do |input|
        next unless input["required"] && !input.key?("default") && !inputs.key?(input["name"])

        found << "#{label} inputs: #{body['name']} needs a value for the run input #{input['name']}"
      end
      inputs.each do |name, binding|
        found.concat(input_source_errors(label, step["key"], name, binding, context))
      end
      found
    end

    def input_source_errors(label, step_key, name, binding, context)
      strict = binding.is_a?(Hash) && binding["output"] ? binding.except("creates_dependency") : binding
      source_errors(label, step_key, name, strict, context).map { |message| message.sub("#{label} port_bindings: ", "#{label} inputs: ") }
    end

    def collect_errors(label, body, collect)
      Array(collect).filter_map do |entry|
        key = entry.is_a?(Hash) ? entry["step_key"] : nil
        next if body["steps"].any? { |candidate| candidate["key"] == key }

        "#{label} collect: #{body['name']} has no step #{key}"
      end
    end

    def workflows_by_key
      @workflows_by_key ||= @package.section("workflows").index_by { |workflow| workflow["key"] }
    end

    # Who runs whom, over the whole package: the checks of RunWorkflowCheck on package keys, so a package that would fail
    # its install fails here instead. A chain is at most two levels, a workflow doesn't run itself, directly or through
    # another, and a For each stays out of any workflow that is run by another and any that runs a loop.
    def run_workflow_graph_errors
      runs = run_steps
      edges = runs.to_h { |workflow| [ workflow["key"], run_steps_of(workflow).map { |step| step.dig("kind_config", "workflow") }.select { |key| workflows_by_key.key?(key) }.uniq ] }
      cycles = cycle_errors(edges)
      return cycles + self_run_errors(runs) if cycles.any? || self_run_errors(runs).any?

      depth_errors(runs, edges) + loop_errors(runs, edges)
    end

    def run_steps = @package.section("workflows").select { |workflow| run_steps_of(workflow).any? }

    def run_steps_of(workflow) = workflow["steps"].select { |step| step["kind"] == "run_workflow" }

    def self_run_errors(workflows)
      workflows.flat_map do |workflow|
        run_steps_of(workflow).select { |step| step.dig("kind_config", "workflow") == workflow["key"] }
                              .map { |step| "workflow #{workflow['key']} step #{step['key']}: #{workflow['key']} can't run itself" }
      end
    end

    def cycle_errors(edges)
      pairs = edges.flat_map do |from, targets|
        targets.select { |to| to != from && reaches?(edges, to, from) }.map { |to| [ from, to ].sort }
      end
      pairs.uniq.map { |first, second| "workflows #{first} and #{second} run each other" }
    end

    def reaches?(edges, from, target, seen = Set.new)
      return false unless seen.add?(from)

      Array(edges[from]).any? { |child| child == target || reaches?(edges, child, target, seen) }
    end

    def chain(edges, key, seen = Set.new)
      return 0 unless seen.add?(key)

      Array(edges[key]).map { |child| 1 + chain(edges, child, seen.dup) }.max || 0
    end

    def depth_errors(workflows, edges)
      parents = Hash.new { |hash, key| hash[key] = [] }
      edges.each { |from, targets| targets.each { |to| parents[to] << from } }
      workflows.flat_map do |workflow|
        run_steps_of(workflow).filter_map do |step|
          body = step.dig("kind_config", "workflow")
          next unless workflows_by_key.key?(body)
          next unless chain(parents, workflow["key"]) + 1 + chain(edges, body) > Workflows::RunWorkflowCheck::MAX_DEPTH

          "workflow #{workflow['key']} step #{step['key']}: #{Workflows::RunWorkflowCheck::DEPTH}"
        end
      end
    end

    def loop_errors(workflows, edges)
      workflows.flat_map do |workflow|
        run_steps_of(workflow).filter_map do |step|
          body = step.dig("kind_config", "workflow")
          next unless workflows_by_key.key?(body)

          nested = (step.dig("kind_config").to_h.key?("for_each") && run_by_another?(edges, workflow["key"])) || loops_from?(edges, body)
          "workflow #{workflow['key']} step #{step['key']}: #{body} repeats another workflow itself; a For each can't be nested" if nested
        end
      end
    end

    def run_by_another?(edges, key) = edges.any? { |from, targets| from != key && targets.include?(key) }

    def loops_from?(edges, key)
      ([ key ] + descendants(edges, key)).any? do |candidate|
        run_steps_of(workflows_by_key[candidate]).any? { |step| step["kind_config"].to_h.key?("for_each") }
      end
    end

    def descendants(edges, key, seen = Set.new)
      Array(edges[key]).flat_map { |child| seen.add?(child) ? [ child ] + descendants(edges, child, seen) : [] }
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
