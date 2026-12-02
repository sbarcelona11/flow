# frozen_string_literal: true

module DataFlow
  # What would go wrong with a workflow's files and references at run time, found
  # while it is still being edited (docs/design/at-references.md §6). It reads a
  # saved workflow, or the builder's unsaved payload, as one graph: the sessions,
  # their "Run after" edges, their declared inputs and outputs, what is attached
  # to them, and the `@` references in their instructions.
  #
  # Errors are what fails a run for certain; warnings are what probably will.
  # Neither blocks a save. WorkflowService.enqueue refuses a run with errors.
  class Check
    # `block` is an action step's module block reference and its arguments, when it has one; `arguments` is any
    # action step's, whose `{{output:…}}` tokens read the files of earlier steps.
    # `budget_cents` and `runtime` are an agent step's cap and pinned runtime (`required_agent_runtime`), nil on any other.
    # `target` is an action step's kind_config.
    # `port_bindings` and `composite` are a block instance's stored port map (nil for a legacy step) and its `{ref, instance, node}`.
    # `branches` is a step's `branch_dependencies` (dependency key => "then" or "else"), nil for a step on no branch.
    # `run_inputs` is a Run a workflow step's `inputs` (body input name => binding), nil on any other step.
    # `loop` is a For each step's `{ "items" => binding, "workflow_id" => the body }`, nil on any other step.
    Node = Data.define(:key, :name, :instructions, :depends_on, :asset_ids, :attached, :inputs, :outputs, :block, :arguments,
                       :budget_cents, :runtime, :target, :port_bindings, :composite, :branches, :run_inputs, :loop) do
      def initialize(block: nil, arguments: nil, budget_cents: nil, runtime: nil, target: nil, port_bindings: nil, composite: nil,
                     branches: nil, run_inputs: nil, loop: nil, **attributes) = super
    end

    # A reference to a resource a session is entitled to the way
    # SessionConfigResolver decides it: attached to the step, in the workflow's
    # base list, or — when the workflow inherits — anything the project can see.
    Resource = Data.define(:model, :column, :base_key, :label, :fix_kind, :fix_key) do
      def visible(project) = model.constantize.visible_for_project(project)
    end

    RESOURCES = {
      "mcp" => Resource.new("MCPServer", "mcp_server_ids", "base_mcp_server_ids", "MCP server",
                            "attach_mcp_server", :mcpServerId),
      "tool" => Resource.new("Tool", "tool_ids", "base_tool_ids", "tool", "attach_tool", :toolId),
      "skill" => Resource.new("Skill", "skill_ids", "base_skill_ids", "skill", "attach_skill", :skillId),
      "config_item" => Resource.new("ConfigItem", "config_item_ids", "base_config_item_ids", "config item",
                                    "attach_config_item", :configItemId)
    }.freeze

    Issue = Data.define(:severity, :code, :step_key, :field, :message, :token, :fix) do
      def error? = severity == "error"

      def as_json(*)
        { severity: severity, code: code, stepKey: step_key, field: field, message: message,
          token: token, fix: fix }.compact
      end
    end

    # The checks a step's own launch repeats (PrepareStepActivity): a reference
    # that cannot be honoured fails the step before its session starts.
    REFERENCE_CODES = %w[ref_missing ref_not_attached output_not_upstream output_undeclared body_output_not_collected].freeze

    # What a save refuses about a block instance's wiring, on top of the reference codes.
    BINDING_SAVE_CODES = (REFERENCE_CODES + %w[binding_cycle type_mismatch]).freeze

    OPTIONAL_INPUT_TOKEN = /\{\{context:input\.([a-z0-9_]+)\}\}/

    SPEC_FIELDS = { inputs: [ "inputAssetSpecs", "input" ], outputs: [ "outputAssetSpecs", "output" ] }.freeze

    # `context_keys` and `context_types` are what the workflow's triggers provide to a `context` binding (key => type):
    # nil while no catalog is wired in, which skips the check.
    def self.for_workflow(workflow, project:, run_input_asset_ids: nil, context_keys: nil, context_types: nil)
      nodes = workflow.steps.not_deleted.order(:position).includes(:resource_links).map do |step|
        Node.new(key: step.id.to_s, name: step.name, instructions: step.instructions.to_s,
                 depends_on: Array(step.depends_on_step_ids).map(&:to_s),
                 asset_ids: integers(step.asset_ids),
                 attached: RESOURCES.transform_values { |r| integers(step.public_send(r.column)) },
                 inputs: step.input_specs, outputs: step.output_specs,
                 block: (block_of(step.kind_config) if step.action?), arguments: (arguments_of(step.kind_config) if step.action?),
                 budget_cents: (step.budget_cents if step.kind_agent?), runtime: (step.required_agent_runtime.presence if step.kind_agent?),
                 target: (step.kind_config.to_h.stringify_keys if step.action?),
                 port_bindings: step.port_bindings, composite: step.composite, branches: step.branch_dependencies,
                 run_inputs: (step.kind_config.to_h["inputs"] if step.kind_run_workflow?),
                 loop: (loop_of(step.kind_config) if step.kind_run_workflow?))
      end
      new(project: project, nodes: nodes, config: workflow.linked_config, run_input_asset_ids: run_input_asset_ids,
          context_keys: context_keys, context_types: context_types)
    end

    # @param payload [Hash] the builder's Save body (WorkflowAggregateSave)
    def self.for_payload(workflow, payload, project:, context_keys: nil, context_types: nil)
      payload = payload.to_h.deep_stringify_keys
      nodes = Array(payload["steps"]).map do |step|
        Node.new(key: (step["key"].presence || step["id"]).to_s, name: step["name"].to_s,
                 instructions: step["instructions"].to_s,
                 depends_on: Array(step["depends_on_step_ids"]).map(&:to_s),
                 asset_ids: integers(step["asset_ids"]),
                 attached: RESOURCES.transform_values { |r| integers(step[r.column]) },
                 inputs: AssetSpec.list(step["input_asset_specs"]), outputs: payload_outputs(step),
                 block: (block_of(step["kind_config"]) if step["kind"] == "action"),
                 arguments: (arguments_of(step["kind_config"]) if step["kind"] == "action"),
                 budget_cents: (step["budget_cents"] if step["kind"].blank? || step["kind"] == "agent"),
                 runtime: (step["required_agent_runtime"].presence if step["kind"].blank? || step["kind"] == "agent"),
                 target: (step["kind_config"].to_h.stringify_keys if step["kind"] == "action"),
                 port_bindings: step["port_bindings"], composite: step["composite"], branches: step["branch_dependencies"],
                 run_inputs: (step["kind_config"].to_h["inputs"] if step["kind"] == "run_workflow"),
                 loop: (loop_of(step["kind_config"]) if step["kind"] == "run_workflow"))
      end
      new(project: project, nodes: nodes, config: workflow.linked_config.merge(payload["config"].to_h),
          context_keys: context_keys, context_types: context_types)
    end

    def self.loop_of(kind_config)
      config = kind_config.to_h.stringify_keys
      items = config["for_each"]["items"] if config["for_each"].is_a?(Hash)
      { "items" => items, "workflow_id" => config["workflow_id"] } if items.is_a?(Hash)
    end

    def self.block_of(kind_config)
      config = kind_config.to_h.stringify_keys
      return nil unless config["block"].is_a?(String) && config["block"].present?

      { "ref" => config["block"], "arguments" => config["arguments"].is_a?(Hash) ? config["arguments"].stringify_keys : {} }
    end

    def self.arguments_of(kind_config)
      arguments = kind_config.to_h.stringify_keys["arguments"]
      arguments.is_a?(Hash) ? arguments : {}
    end

    # An action writes the one file its kind_config names, whatever output specs the payload carries.
    def self.payload_outputs(step)
      return AssetSpec.list(step["output_asset_specs"]) unless step["kind"] == "action"

      name = step["kind_config"].to_h.stringify_keys["output_name"].presence || Step::ACTION_DEFAULT_OUTPUT_NAME
      AssetSpec.list([ { "name" => name } ])
    end

    def self.integers(ids) = Array(ids).compact_blank.map(&:to_i)

    # @param run_input_asset_ids [Array<Integer>, nil] the files picked for a run
    #   about to start; nil while editing, when nobody knows them yet
    def initialize(project:, nodes:, config:, run_input_asset_ids: nil, context_keys: nil, context_types: nil)
      @project = project
      @context_keys = context_keys&.map(&:to_s)
      @context_types = context_types&.to_h { |key, type| [ key.to_s, type ] }
      @nodes = nodes
      @by_key = nodes.index_by(&:key)
      @graph = Graph.new(nodes.to_h { |node| [ node.key, node.depends_on ] })
      @branch_paths = Workflows::BranchPaths.compute(nodes.to_h do |node|
        [ branch_key(node.key), { deps: node.depends_on.map { |key| branch_key(key) },
                                  branches: Hash(node.branches).to_h { |key, branch| [ branch_key(key), branch.to_s ] } } ]
      end)
      @base_asset_ids = self.class.integers(config["base_asset_ids"])
      @base_ids = RESOURCES.transform_values { |r| self.class.integers(config[r.base_key]) }
      @optional_inputs = Workflows::RunInputs.declared(config).reject { |input| input.required || !input.default.nil? }.to_set(&:name)
      @inherit_all = ActiveModel::Type::Boolean.new.cast(config["inherit_all_project_resources"]) || false
      @run_input_asset_ids = run_input_asset_ids && self.class.integers(run_input_asset_ids)
    end

    def issues
      @issues ||= @nodes.flat_map do |node|
        upstream = @graph.upstream(node.key)
        reference_issues(node, upstream) + argument_reference_issues(node, upstream) + brace_issues(node) + spec_issues(node) +
          input_issues(node, upstream) + collision_issues(node, upstream) + type_issues(node) + budget_issues(node) + credential_issues(node) +
          awaiting_review_issues(node) + revocation_issues(node) + binding_issues(node, upstream) + binding_type_issues(node) +
          run_input_issues(node, upstream) + block_unavailable_issues(node) + unbound_port_issues(node) + optional_input_issues(node) + maybe_dead_issues(node)
      end
    end

    # Only the `{{output:…}}` tokens of action arguments: what a save refuses (Actions::OutputReferences).
    def argument_issues
      @nodes.flat_map { |node| argument_reference_issues(node, @graph.upstream(node.key)) }
    end

    # What a save refuses about wired blocks: a binding to a step that is gone, not upstream, undeclared or its own, a cycle,
    # and a type the port rule refuses.
    def binding_reference_issues
      @nodes.flat_map do |node|
        upstream = @graph.upstream(node.key)
        binding_issues(node, upstream) + binding_type_issues(node) + run_input_issues(node, upstream)
      end.select { |found| found.error? && found.code.in?(BINDING_SAVE_CODES) }
    end

    def errors = issues.select(&:error?)

    def warnings = issues.reject(&:error?)

    private

    # ---- references ---------------------------------------------------------

    def reference_issues(node, upstream)
      InstructionReferences.scan(node.instructions).uniq(&:text).filter_map do |ref|
        unless ref.valid?
          next issue(node, "error", "ref_missing", "instructions",
                     "#{quote(node)} has a reference that cannot be read: #{ref.text}", ref)
        end

        case ref.type
        when "asset" then asset_issue(node, ref)
        when *RESOURCES.keys then resource_issue(node, ref, RESOURCES.fetch(ref.type))
        when "step" then step_issue(node, ref, upstream)
        when "output" then output_issue(node, ref, upstream)
        end
      end
    end

    def asset_issue(node, ref)
      asset = assets[ref.id]
      unless asset
        return issue(node, "error", "ref_missing", "instructions",
                     "#{quote(node)} references an asset that was deleted or is not in this project (##{ref.id}).", ref)
      end
      return nil if available_asset_ids(node).include?(asset.id)

      issue(node, "error", "ref_not_attached", "instructions",
            "#{quote(node)} references #{asset.picker_name}, which is not attached to it.", ref,
            fix: { kind: "attach_asset", assetId: asset.id })
    end

    def resource_issue(node, ref, resource)
      row = rows(ref.type)[ref.id]
      unless row
        return issue(node, "error", "ref_missing", "instructions",
                     "#{quote(node)} references a #{resource.label} that was removed, disabled or is not " \
                     "available to this project (##{ref.id}).", ref)
      end
      return nil if available_ids(node, ref.type).include?(row.id)

      issue(node, "error", "ref_not_attached", "instructions",
            "#{quote(node)} references #{resource.label} #{row.picker_name}, which is not attached to it.", ref,
            fix: { :kind => resource.fix_kind, resource.fix_key => row.id })
    end

    def step_issue(node, ref, upstream)
      target = @by_key[ref.id]
      unless target
        return issue(node, "error", "ref_missing", "instructions",
                     "#{quote(node)} references a session that is no longer in this workflow.", ref)
      end
      return nil if target.key == node.key || upstream.include?(target.key)

      issue(node, "warning", "step_not_upstream", "instructions",
            "#{quote(node)} mentions #{quote(target)}, which does not run before it, so its results are not available yet.",
            ref, fix: dependency_fix(node, target))
    end

    def output_issue(node, ref, upstream)
      producer = @by_key[ref.id]
      unless producer
        return body_output_issue(node, ref.id, "instructions", ref) ||
               issue(node, "error", "ref_missing", "instructions",
                     "#{quote(node)} references an output of a session that is no longer in this workflow.", ref)
      end
      name = AssetSpec.normalize_name(ref.name)
      unless producer.outputs.any? { |spec| spec.plain? && spec.name == name }
        return issue(node, "error", "output_undeclared", "instructions",
                     "#{quote(node)} references #{name}, which #{quote(producer)} does not declare as an output.", ref)
      end
      return nil if producer.key == node.key || upstream.include?(producer.key)

      issue(node, "error", "output_not_upstream", "instructions",
            "#{quote(node)} reads #{name} from #{quote(producer)}, which does not run before it.", ref,
            fix: dependency_fix(node, producer))
    end

    # The runtime reads the file by exactly the name written, so unlike an instruction's `@` reference a name is not
    # normalised, and a step cannot read its own output.
    def argument_reference_issues(node, upstream)
      return [] unless node.arguments

      shape_issues = Actions::FileLinks.errors(node.arguments).map { |message| issue(node, "error", "invalid_file_link", "arguments", "#{quote(node)}: #{message}.") }
      refs = Actions::OutputInputs.references(node.arguments) + Actions::FileLinks.references(node.arguments)
      shape_issues + refs.uniq(&:text).filter_map do |ref|
        unless ref.valid?
          next issue(node, "error", "ref_missing", "arguments", "#{quote(node)} has an output reference that cannot be read: #{ref.text}", ref)
        end
        next file_link_asset_issue(node, ref) if ref.type == "asset"

        producer = @by_key[ref.id]
        if producer.nil?
          body_output_issue(node, ref.id, "arguments", ref) ||
            issue(node, "error", "ref_missing", "arguments", "#{quote(node)} reads an output of a step that is no longer in this workflow.", ref)
        elsif producer.key == node.key
          issue(node, "error", "output_not_upstream", "arguments", "#{quote(node)} reads its own output #{ref.name}, which a step can't do.", ref)
        elsif producer.outputs.none? { |spec| spec.plain? && spec.name == ref.name }
          issue(node, "error", "output_undeclared", "arguments",
                "#{quote(node)} reads #{ref.name}, which #{quote(producer)} does not declare as an output.", ref)
        elsif !upstream.include?(producer.key)
          issue(node, "error", "output_not_upstream", "arguments",
                "#{quote(node)} reads #{ref.name} from #{quote(producer)}, which does not run before it.", ref,
                fix: dependency_fix(node, producer))
        end
      end
    end

    def file_link_asset_issue(node, ref)
      return nil if assets[ref.id]

      issue(node, "error", "ref_missing", "arguments",
            "#{quote(node)} links a file that was deleted or is not an active file of this project (##{ref.id}).", ref)
    end

    # Adding the edge is the fix unless the target already runs after this
    # session — then the edge would close a cycle.
    def dependency_fix(node, target)
      return nil if @graph.upstream(target.key).include?(node.key)

      { kind: "add_dependency", stepKey: target.key }
    end

    def brace_issues(node)
      InstructionReferences.unknown_braces(node.instructions).reject { |braces| port_token?(node, braces) }.map do |braces|
        issue(node, "warning", "unknown_braces", "instructions",
              "#{quote(node)} contains #{braces}, which reaches the agent as written: nothing replaces it.",
              nil, token: braces)
      end
    end

    def port_token?(node, braces) = node.port_bindings.is_a?(Hash) && braces.match?(Modules::Composite::WHOLE_PORT)

    # ---- branches -----------------------------------------------------------------

    # A step on the other branch of a condition (or on one branch while this step also runs on the other) is skipped when
    # that branch is not taken, and the file it would have written is not there.
    def maybe_dead_issues(node)
      reader_paths = @branch_paths.fetch(branch_key(node.key), Set.new)
      producers_read(node).filter_map do |producer, field|
        paths = @branch_paths.fetch(branch_key(producer.key), Set.new)
        id, branch = paths.sort_by(&:to_s).find { |pair| !reader_paths.include?(pair) || reader_paths.include?([ pair.first, opposite(pair.last) ]) }
        next unless id

        issue(node, "warning", "output_maybe_dead", field,
              "#{producer.name} runs only on the #{branch} branch of #{@by_key[id.to_s]&.name || 'a condition'}; this step may find its output missing.")
      end
    end

    def opposite(branch) = branch == "then" ? "else" : "then"

    # Ids compare as integers where they are ids; a builder key such as `new-2` stays a string.
    def branch_key(key) = Integer(key.to_s, 10, exception: false)&.to_s || key.to_s

    # Each producer this step reads, once, with the field that reads it: the first of instructions, arguments, bindings.<port>.
    def producers_read(node)
      fields = {}
      InstructionReferences.scan(node.instructions).select { |ref| ref.valid? && ref.type == "output" }
                           .each { |ref| fields[ref.id.to_s] ||= "instructions" }
      Actions::OutputInputs.references(node.arguments).select(&:valid?).each { |ref| fields[ref.id.to_s] ||= "arguments" } if node.arguments
      consumed_bindings(node).each do |port, source|
        fields[source.dig("output", "step").to_s] ||= "bindings.#{port}" if source["output"].is_a?(Hash)
      end
      fields.filter_map { |key, field| [ @by_key[key], field ] if key != node.key && @by_key[key] }
    end

    # ---- block port bindings ----------------------------------------------------

    def binding_issues(node, upstream)
      consumed_bindings(node).flat_map do |port, source|
        field = "bindings.#{port}"
        if source["output"].is_a?(Hash)
          [ output_binding_issue(node, upstream, field, source["output"]) ].compact
        elsif source["context"].is_a?(String)
          context_binding_issues(node, field, source["context"])
        elsif source["literal"].is_a?(String) && Authoring::CredentialScan.provider_key?(source["literal"])
          [ issue(node, "warning", "credential_in_binding", field,
                  "#{field} looks like a secret key. Put it in a Config Item and reference it instead, so it is not stored in the workflow.") ]
        else
          []
        end
      end
    end

    # The files a Run a workflow step feeds its body's inputs from: the step must run before it and declare the file. A step
    # reference that is not a step of this workflow (a draft key left over, another workflow's id) is a missing step.
    def run_input_issues(node, upstream)
      node.run_inputs.to_h.filter_map do |name, source|
        output = source["output"] if source.is_a?(Hash)
        output_binding_issue(node, upstream, "inputs.#{name}", output) if output.is_a?(Hash)
      end + loop_items_issues(node, upstream)
    end

    # The list a For each repeats over: read from an earlier step like a run input, and a list whose items the body takes.
    def loop_items_issues(node, upstream)
      source = node.loop&.dig("items")
      return [] unless source.is_a?(Hash)

      if source["output"].is_a?(Hash)
        found = output_binding_issue(node, upstream, "for_each.items", source["output"])
        return [ found ] if found
      elsif source["context"].is_a?(String)
        warnings = context_binding_issues(node, "for_each.items", source["context"])
      end
      Array(warnings) + loop_items_type_issues(node, source)
    end

    def loop_items_type_issues(node, source)
      type = producer_type(source)
      return [] if type.nil? || [ Modules::PortTypes::FILE, Modules::PortTypes::RECORD ].include?(type)

      element = Modules::Manifest.unwrap_list(type)
      if element == type
        producer = @by_key[source.dig("output", "step").to_s] if source["output"].is_a?(Hash)
        what = producer ? quote(producer) : source["context"].to_s
        return [ issue(node, "error", "type_mismatch", "for_each.items", "#{what} is #{Modules::PortTypes.friendly(type)}, not a list, so #{quote(node)} can't repeat over it.") ]
      end

      body = loop_body(node)
      declared = body && Workflows::RunInputs.declared(body).find { |input| input.name == Workflows::ForEach::ITEM_INPUT }
      return [] if declared.nil? || Modules::PortTypes.check(element, declared.type).ok

      message = if element == Modules::PortTypes::RECORD
        "The workflow you repeat needs a run input named #{Workflows::ForEach::ITEM_INPUT} that takes a record."
      else
        "The items of this list are #{Modules::PortTypes.friendly(element)} values, but the workflow you repeat takes a record for each item."
      end
      [ issue(node, "error", "type_mismatch", "for_each.items", message) ]
    end

    def loop_body(node)
      id = node.loop["workflow_id"]
      @project && id.is_a?(Integer) ? Workflow.active.not_drafts.find_by(id: id, scope_type: "Project", scope_id: @project.id) : nil
    end

    def output_binding_issue(node, upstream, field, output)
      producer = @by_key[output["step"].to_s]
      file = output["file"].to_s
      if producer.nil?
        body_output_issue(node, output["step"], field) ||
          issue(node, "error", "ref_missing", field, "#{quote(node)} reads an output of a step that is no longer in this workflow.")
      elsif producer.key == node.key
        issue(node, "error", "output_not_upstream", field, "#{quote(node)} reads its own output #{file}, which a step can't do.")
      elsif same_instance?(node, producer)
        issue(node, "error", "output_not_upstream", field,
              "#{quote(node)} reads #{file} from #{quote(producer)}, which is a step of the same block; a binding takes it from outside the block.")
      elsif producer.outputs.none? { |spec| spec.plain? && spec.name == file }
        issue(node, "error", "output_undeclared", field, "#{quote(node)} reads #{file}, which #{quote(producer)} does not declare as an output.")
      elsif @graph.upstream(producer.key).include?(node.key)
        issue(node, "error", "binding_cycle", field,
              "#{quote(node)} reads #{file} from #{quote(producer)}, which runs after it, so this wiring would create a cycle.")
      elsif !upstream.include?(producer.key)
        issue(node, "error", "output_not_upstream", field,
              "#{quote(node)} reads #{file} from #{quote(producer)}, which does not run before it.", fix: dependency_fix(node, producer))
      end
    end

    # A step of a workflow this one repeats is not a step of this workflow: what its runs wrote reaches the parent only
    # through the For each step's collected output.
    def body_output_issue(node, step_id, field, ref = nil)
      return unless @project && step_id.to_s.match?(InstructionReferences::ID)

      ids = @nodes.filter_map { |candidate| candidate.loop&.dig("workflow_id") }.grep(Integer)
      return if ids.empty?

      bodies = Workflow.active.not_drafts.where(id: ids, scope_type: "Project", scope_id: @project.id).pluck(:id)
      inner = Step.unscoped.not_deleted.where(workflow_id: bodies).find_by(id: step_id.to_i) or return
      issue(node, "error", "body_output_not_collected", field,
            "#{quote(node)} reads #{quote(inner)}'s output from inside #{inner.workflow.name}; use the For each step's collected output instead.", ref)
    end

    def context_binding_issues(node, field, key)
      return [] if @context_keys.nil? || context_provided?(key)

      [ issue(node, "warning", "context_unavailable", field,
              "#{quote(node)} reads #{key}, which no trigger of this workflow provides; a run started another way fails this step.") ]
    end

    # A run input that is optional and has no default gets no key when left empty, so a step reading it fails at run time.
    def optional_input_issues(node)
      return [] if @optional_inputs.empty?

      reads = []
      reads += consumed_bindings(node).filter_map { |port, source| [ "bindings.#{port}", source["context"].to_s.delete_prefix("input.") ] if source["context"].to_s.start_with?("input.") }
      reads += node.instructions.to_s.scan(OPTIONAL_INPUT_TOKEN).map { |(name)| [ "instructions", name ] }
      reads += node.arguments.to_h.to_json.scan(OPTIONAL_INPUT_TOKEN).map { |(name)| [ "arguments", name ] }
      reads.select { |_, name| @optional_inputs.include?(name) }.uniq { |_, name| name }.map do |field, name|
        issue(node, "warning", "input_optional_empty", field,
              "#{quote(node)} reads it, but input.#{name} is optional and may be empty: give it a default or make it required.")
      end
    end

    # A field inside a record key is provided with it; a scalar key such as `period.day` has no fields.
    def context_provided?(key)
      @context_keys.include?(key) || record_context_keys.any? { |record| key.start_with?("#{record}.") && @context_keys.include?(record) }
    end

    def record_context_keys
      declared = @context_types.to_h.select { |_, type| type == Modules::PortTypes::RECORD }.keys
      Triggers::OutputCatalog::RECORD_KEYS + declared
    end

    def same_instance?(node, producer)
      instance = node.composite.is_a?(Hash) ? node.composite["instance"] : nil
      instance.present? && producer.composite.is_a?(Hash) && producer.composite["instance"] == instance
    end

    def binding_type_issues(node)
      manifest = composite_manifest(node)
      return [] unless manifest

      consumed_bindings(node).filter_map do |port, source|
        consumer_type = port_type(manifest.ports.dig("in", port))
        verdict = binding_verdict(node, port, source, consumer_type)
        issue(node, "error", "type_mismatch", "bindings.#{port}", verdict.reason) unless verdict.ok
      end
    end

    def binding_verdict(node, port, source, consumer_type)
      return Modules::PortTypes.check_literal(source["literal"], consumer_type) if source["literal"].is_a?(String)

      file = source.dig("output", "file") if source["output"].is_a?(Hash)
      Modules::PortTypes.check_binding(producer_type(source), consumer_type, file: file, whole_argument: whole_argument?(node, port))
    end

    # An output bound to a port that is a whole action argument is parsed as JSON when the step runs.
    def whole_argument?(node, port)
      node.arguments.is_a?(Hash) && Modules::Composite.whole_token?(node.arguments, "{{port:#{port}}}")
    end

    # One warning per instance, on its first step in order, so the wiring is not silently unchecked.
    def block_unavailable_issues(node)
      return [] unless node.port_bindings.is_a?(Hash) && node.composite.is_a?(Hash) && node.composite["ref"].is_a?(String) && composite_manifest(node).nil?

      @unavailable_reported ||= Set.new
      return [] unless @unavailable_reported.add?(node.composite["instance"] || node.key)

      [ issue(node, "warning", "block_unavailable", "composite",
              "#{node.composite['ref']} is not an available block of this project, so the types of its ports are not checked.") ]
    end

    def producer_type(source)
      if source["literal"].is_a?(String) then Modules::PortTypes::STRING
      elsif source["context"].is_a?(String) then @context_types&.dig(source["context"])
      elsif source["output"].is_a?(Hash) then output_type(@by_key[source["output"]["step"].to_s], source["output"]["file"].to_s)
      end
    end

    def output_type(producer, file)
      return nil unless producer
      return Workflows::CollectedOutput.list_type(file) if producer.loop && producer.outputs.any? { |spec| spec.plain? && spec.name == file }
      return Modules::PortTypes::FILE if (producer.block || producer.composite) && Modules::BlockOutput.image_file?(file)

      manifest = composite_manifest(producer)
      exposed = manifest&.ports&.fetch("out", {})&.values&.find { |port| port.is_a?(Hash) && port["step"] == producer.composite["node"] && port["output"] == file }
      type = port_type(exposed)
      return type if type
      return (Nodes::Contract.output_type(producer.target, file) if producer.target) if producer.block.nil?

      port_type(block_entry(producer.block["ref"])&.ports&.dig("out", Modules::BlockOutput.port_of(file)))
    end

    def port_type(port) = port.is_a?(Hash) ? port["type"] : port

    # The ports a node reads: the ones its text and arguments name, and the ones the block's manifest says its step waits on.
    def consumed_bindings(node)
      map = node.port_bindings
      return {} unless map.is_a?(Hash)

      (read_ports(node) + waiting_ports(node)).uniq.filter_map { |name| [ name, map[name] ] if map[name].is_a?(Hash) }.to_h
    end

    def read_ports(node)
      names = node.instructions.scan(Modules::Composite::PORT_TOKEN).flatten
      Modules::Composite.each_string(node.arguments) { |text| names.concat(text.scan(Modules::Composite::PORT_TOKEN).flatten) }
      names
    end

    # A stored instance whose map has no entry for a port its text reads renders the port's name (an agent) or nothing
    # (a whole argument). One it waits on no longer orders it, which the Expander refuses at insertion.
    def unbound_port_issues(node)
      map = node.port_bindings
      return [] unless map.is_a?(Hash)

      reads = read_ports(node).uniq.reject { |name| map[name].is_a?(Hash) }.map do |name|
        issue(node, "warning", "port_unbound", "bindings.#{name}",
              "#{quote(node)} reads the input #{name}, which is not connected, so it runs with #{name} left out.")
      end
      waits = waits_without_order(node, map)
      reads + waits.map do |name|
        issue(node, "error", "port_wait_unbound", "bindings.#{name}",
              "#{quote(node)} waits on the input #{name}, which is not connected: without it the order would be lost.")
      end
    end

    # A waiting port must be bound to a step's output, which is what orders the step after it. When it is not, the step
    # keeps its order only through a dependency on a step outside its own block instance.
    def waits_without_order(node, map)
      lost = ordering_ports(node).reject { |name| map[name].is_a?(Hash) && map[name]["output"].is_a?(Hash) }
      return [] if lost.empty?

      outside = node.depends_on.any? { |key| (other = @by_key[key]) && !same_instance?(node, other) }
      outside ? [] : lost
    end

    # The ports the block's step for this node declares in `depends_on` (`port:x`), as opposed to ports it only reads.
    def ordering_ports(node)
      manifest = composite_manifest(node)
      return [] unless manifest

      step = Array(manifest.graph&.dig("steps")).find { |candidate| candidate["key"] == node.composite["node"] }
      Array(step&.dig("depends_on")).filter_map { |dep| dep.delete_prefix("port:") if dep.to_s.start_with?("port:") }
    end

    def waiting_ports(node)
      manifest = composite_manifest(node)
      return [] unless manifest

      waiting_by_node(node.composite["ref"], manifest).fetch(node.composite["node"], [])
    end

    def waiting_by_node(ref, manifest)
      @waiting ||= {}
      @waiting[ref] ||= manifest.ports.fetch("in", {}).keys.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |port, map|
        Modules::Composite.port_consumers(manifest, port).each { |key| map[key] << port }
      end
    end

    def composite_manifest(node)
      ref = node.composite["ref"] if node.composite.is_a?(Hash)
      return nil unless ref.is_a?(String)

      @composite_manifests ||= {}
      return @composite_manifests[ref] if @composite_manifests.key?(ref)

      @composite_manifests[ref] = Modules::Composite.manifest_for(@project, ref, registry: registry)
    end

    # ---- specs ---------------------------------------------------------------

    def spec_issues(node)
      SPEC_FIELDS.flat_map do |list, (field, kind)|
        node.public_send(list).filter_map do |spec|
          severity = spec.required? ? "error" : "warning"
          if spec.blank?
            issue(node, "warning", "spec_name_invalid", field, "#{quote(node)} has an #{kind} with no name; it is ignored.")
          elsif (problem = spec.name_problem)
            issue(node, severity, "spec_name_invalid", field,
                  "#{quote(node)}: #{kind} #{spec.name} #{problem}. Use the file's name, or its path under /workspace/outputs.")
          elsif spec.name_pattern_invalid?
            issue(node, severity, "name_pattern_invalid", field,
                  "#{quote(node)}: #{kind} pattern #{spec.name_pattern} is not a valid regular expression. " \
                  "To match several files, write a glob such as reports/*.md in the name instead.")
          end
        end
      end
    end

    def input_issues(node, upstream)
      node.inputs.filter_map do |spec|
        next unless spec.required? && spec.name && spec.name_problem.nil?
        next if satisfied_by_asset?(node, spec) || satisfied_by_output?(spec, upstream)

        if @run_input_asset_ids && upstream.empty?
          issue(node, "error", "input_unsatisfied", "inputAssetSpecs",
                "#{quote(node)} requires #{spec.name}, but no earlier session, attached asset or file picked for this run provides it.")
        else
          issue(node, "warning", "input_unsatisfied", "inputAssetSpecs",
                "#{quote(node)} requires #{spec.name}, but no earlier session declares it as an output and no attached " \
                "asset has that name. An earlier session must write it, or it must be picked when the run starts.")
        end
      end
    end

    def satisfied_by_asset?(node, spec)
      available_asset_ids(node).any? do |id|
        asset = assets[id]
        asset && (spec.matches?(asset.name) || spec.matches?(asset.picker_name))
      end
    end

    def satisfied_by_output?(spec, upstream)
      upstream.any? do |key|
        @by_key[key]&.outputs&.any? do |output|
          (output.plain? && spec.matches?(output.name)) || (!output.plain? && spec.plain? && output.matches?(spec.name))
        end
      end
    end

    def collision_issues(node, upstream)
      producers = Hash.new { |hash, name| hash[name] = [] }
      upstream.each do |key|
        @by_key[key]&.outputs&.select(&:plain?)&.each { |spec| producers[spec.name] << @by_key[key] }
      end
      producers.select { |_, nodes| nodes.uniq.size > 1 }.map do |name, nodes|
        nodes = nodes.uniq
        issue(node, "warning", "output_collision", "outputAssetSpecs",
              "#{quote(node)} runs after #{nodes.map { |n| quote(n) }.to_sentence}, which all write #{name}; " \
              "it gets the copy from #{quote(nodes.first)}.")
      end
    end

    # ---- typed ports -----------------------------------------------------------

    # A block argument that is exactly one `{{output:<step>:<name>}}` token takes the file a block wrote; when both
    # blocks declare a type for it, the two must be the same. A side with no type is not checked.
    def type_issues(node)
      return [] unless node.block

      node.block["arguments"].filter_map do |argument, value|
        ref = whole_output_reference(value)
        next unless ref

        produced = produced_type(ref)
        expected = block_entry(node.block["ref"])&.config&.dig("properties", argument, "x-type")
        next if produced.nil? || expected.nil? || Modules::PortTypes.check_binding(produced, expected, file: ref.name, whole_argument: true).ok

        type_issue(node, argument, ref, produced, expected)
      end
    end

    # A whole provider key (or a JWT, or a private key) typed into an action's arguments. A warning, never a block: a save
    # from a person is theirs to make, but the value is then readable by everyone who can read the workflow.
    def credential_issues(node)
      return [] unless node.arguments.is_a?(Hash)

      found = []
      walk_arguments(node.arguments, "arguments") { |path, text| found << path if Authoring::CredentialScan.provider_key?(text) }
      found.first(5).map do |path|
        issue(node, "warning", "credential_in_argument", path,
              "#{path} looks like a secret key. Put it in a Config Item and reference it instead, so it is not stored in the workflow.")
      end
    end

    def walk_arguments(value, path, &block)
      case value
      when String then yield path, value
      when Hash then value.each { |key, item| walk_arguments(item, "#{path}.#{key.to_s.first(40)}", &block) }
      when Array then value.each_with_index { |item, index| walk_arguments(item, "#{path}.#{index}", &block) }
      end
    end

    # A step saved against a connector, operation or block that waits for review (C12): the run is refused until a
    # person approves it.
    def awaiting_review_issues(node)
      return [] unless node.target && @project

      catalog = Actions::Catalog.new(@project)
      if catalog.awaiting_review?(node.target)
        name = Actions::Catalog.new(@project, include_awaiting_review: true).find(node.target)&.server_name
        return [ issue(node, "error", "target_awaiting_review", "kindConfig", "Approve #{name} in Connectors → REST APIs before running.") ]
      end
      ref = node.block && node.block["ref"]
      return [] unless ref && block_awaiting_review?(ref)

      [ issue(node, "error", "target_awaiting_review", "kindConfig", "Approve block #{ref} in Blocks before running.") ]
    end

    def revocation_issues(node)
      return [] unless node.target && @project

      @revocations ||= Packages::RevocationCheck.new(@project, @nodes.filter_map(&:target))
      message = @revocations.refusal(node.target)
      message ? [ issue(node, "error", "package_revoked", "kindConfig", message) ] : []
    end

    def block_awaiting_review?(ref)
      return false if block_entry(ref)&.status == "valid"

      @awaiting_registry ||= Modules::Registry.new(@project, include_awaiting_review: true)
      entry = @awaiting_registry.block(ref)
      entry.status == "valid" && entry.awaiting_review
    rescue Modules::Registry::Unknown
      false
    end

    def budget_issues(node)
      return [] if node.budget_cents.blank? || node.runtime.blank?

      runtime = AgentRuntime.all.find { |candidate| candidate.id == node.runtime }
      return [] if runtime.nil? || runtime.reports_cost?

      message = if runtime.cost_at_cleanup?
        "#{runtime.label} reports cost only when a session ends, so this step's budget cap can't stop it while it " \
          "runs; the cost counts afterwards."
      else
        "#{runtime.label} never reports cost, so this step's budget cap can't stop it and its spend is not counted."
      end
      [ issue(node, "warning", "budget_not_enforced", "budgetCents", message) ]
    end

    def whole_output_reference(value)
      return nil unless value.is_a?(String)

      refs = InstructionReferences.scan(value)
      refs.first if refs.one? && refs.first.type == "output" && refs.first.valid? && refs.first.text == value
    end

    def produced_type(ref)
      producer = @by_key[ref.id]
      return nil unless producer
      return Nodes::Contract.output_type(producer.target, ref.name) if producer.block.nil? && producer.target&.dig("target") == "rest_operation"
      return Modules::PortTypes::FILE if producer.block && Modules::BlockOutput.image_file?(ref.name)

      ports = producer.block && block_entry(producer.block["ref"])&.ports
      ports&.dig("out", Modules::BlockOutput.port_of(ref.name))
    end

    def type_issue(node, argument, ref, produced, expected)
      producer = @by_key[ref.id]
      detail = if produced == "list<#{expected}>"
        "#{quote(producer)} produces a list of #{expected} and #{quote(node)} takes one: it needs a For each item step."
      else
        "#{quote(node)} expects #{expected} for #{argument}, but #{quote(producer)} produces #{produced}."
      end
      issue(node, "error", "type_mismatch", "arguments.#{argument}", detail, ref)
    end

    def registry = (@registry ||= Modules::Registry.new(@project))

    def block_entry(ref)
      return nil unless @project

      @block_entries ||= {}
      return @block_entries[ref] if @block_entries.key?(ref)

      @block_entries[ref] = begin
        entry = registry.block(ref)
        entry if entry.manifest
      rescue Modules::Registry::Unknown
        nil
      end
    end

    # ---- lookups -------------------------------------------------------------

    def available_asset_ids(node)
      (@base_asset_ids + node.asset_ids + @run_input_asset_ids.to_a).uniq
    end

    def available_ids(node, type)
      (@base_ids.fetch(type) + node.attached.fetch(type) + inherited_ids(type) + server_config_item_ids(node, type)).uniq
    end

    def inherited_ids(type)
      return [] unless @inherit_all && @project

      @inherited ||= {}
      @inherited[type] ||= RESOURCES.fetch(type).visible(@project).pluck(:id)
    end

    # An attached MCP server whose headers or env name a config item
    # (`config_item:NAME`) entitles the session to it, as the resolver does.
    def server_config_item_ids(node, type)
      return [] unless type == "config_item" && @project

      names = RESOURCES["mcp"].visible(@project).where(id: available_ids(node, "mcp")).flat_map(&:config_item_refs)
      names.empty? ? [] : ConfigItem.visible_for_project(@project).where(name: names.uniq).pluck(:id)
    end

    def assets
      @assets ||= begin
        ids = @nodes.flat_map { |node| InstructionReferences.ids(node.instructions, "asset") + node.asset_ids + link_asset_ids(node) }
        ids += @base_asset_ids + @run_input_asset_ids.to_a
        @project ? Asset.accessible_from_project(@project).where(id: ids.uniq).index_by(&:id) : {}
      end
    end

    def link_asset_ids(node)
      Actions::FileLinks.references(node.arguments).select { |ref| ref.type == "asset" && ref.valid? }.map(&:id)
    end

    def rows(type)
      @rows ||= {}
      @rows[type] ||= begin
        ids = @nodes.flat_map { |node| InstructionReferences.ids(node.instructions, type) }.uniq
        @project && ids.any? ? RESOURCES.fetch(type).visible(@project).where(id: ids).index_by(&:id) : {}
      end
    end

    def quote(node) = %("#{node.name}")

    def issue(node, severity, code, field, message, ref = nil, token: nil, fix: nil)
      Issue.new(severity: severity, code: code, step_key: node.key, field: field, message: message,
                token: token || ref&.text, fix: fix)
    end
  end
end
