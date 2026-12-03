# frozen_string_literal: true

module Workflows
  # "Make loop": reads a selection of a workflow's saved steps as the body of a For each, without writing anything.
  #
  # What crosses the selection boundary decides the wiring, as it does for Modules::Composite::Extractor:
  # - the list to repeat is the For each `items` binding, and the body gets the run input `item`;
  # - an output of an unselected step read inside, or a run input of the workflow, becomes a body input the node binds;
  # - a dependency on an unselected step stays a dependency of the node;
  # - an output of a selected step read outside is collected, and its readers are repointed to the node's list.
  #
  # Anything that cannot be read one way is refused with a sentence (Invalid), never guessed. Body steps carry the
  # rewritten text and edges under keys; the steps themselves are copied from `source_step_id` when the plan is applied.
  class LoopExtractor
    include Modules::Composite::Naming

    Plan = Struct.new(:body_steps, :body_inputs, :node, :collects, :dependencies, :repoints, :warnings, keyword_init: true)

    class Invalid < StandardError; end

    CONTEXT_TOKEN = /\{\{context:([^{}\n]+)\}\}/
    PERIOD_KEY = /\A(period\.|fired_at\z)/
    TEXT_FILES = %w[.md .txt].freeze
    COLLECT_FOLDER = Step::RUN_WORKFLOW_DEFAULT_OUTPUT_NAME
    KEY_TOKEN = /\{\{(?:output|step):([^{}:\n]+)(?::[^{}\n]*)?\}\}/
    COPIED_FIELDS = %w[agent_id allow_non_interactive budget_cents skip_policy on_failure max_retries preferred_model reasoning_effort
                       bmad_enabled required_agent_runtime input_asset_specs output_asset_specs composite].freeze

    def initialize(workflow:, step_ids:, items:, name:, user:, item_key: nil)
      @workflow = workflow
      @requested = Array(step_ids)
      @items = items.respond_to?(:to_h) ? items.to_h.stringify_keys : {}
      @name = name.to_s.strip
      @user = user
      @item_key = item_key.to_s.strip.presence
      @warnings = []
      @inputs = {}
      @dependencies = Set.new
      @collects = []
      @repoints = []
    end

    # Writes the plan in one transaction under the parent's lock, or nothing: a body workflow with copies of the selected steps,
    # a For each node in the parent, the originals soft-deleted (old runs keep their step names) and their readers repointed.
    def call
      refuse_unless_allowed!
      result = nil
      Versions.save!(@workflow, actor: Versions::Actor.ui(@user)) do
        plan = self.plan
        flow_before = data_flow_errors(@workflow)
        body = create_body(plan)
        node = add_node(plan, body)
        repoint!(plan, node)
        @steps.each(&:soft_delete!)
        check_data_flow!(flow_before, body)
        result = { body: body, node: node, plan: plan }
      end
      result
    rescue ActiveRecord::RecordInvalid => e
      raise Invalid, "This selection can't be made a loop: #{e.record.errors.full_messages.to_sentence}"
    rescue ActiveRecord::RecordNotUnique
      raise Invalid, "A workflow named #{@workflow.name} / #{@name} already exists in this project. Pick another name for the loop."
    end

    def plan
      raise Invalid, "Give the loop a name." if @name.blank?

      check_body_name!
      load_steps!
      check_boundary!
      assign_keys
      check_governance!
      check_outside_sends!
      check_cycle!
      body = @steps.map { |step| body_step(step) }
      collect_outputs!
      finish(body)
    end

    private

    def refuse_unless_allowed!
      company = @workflow.scope.company
      raise Invalid, "Loops are not enabled for this company." unless Feature.enabled?(:workflow_control_nodes, company: company)

      context = ProjectContext.new(@user, {}, project: @workflow.scope)
      allowed = Web::Company::Projects::WorkflowsPolicy.new(context, @workflow.scope).update? &&
                Web::Company::Projects::WorkflowRunsPolicy.new(context, @workflow.scope).create?
      raise Invalid, "You can't edit this workflow and run the loop's body, so you can't make a loop here." unless allowed
    end

    # What WorkflowService.enqueue refuses a run for, over the whole workflow; only what the move created is held against it.
    def data_flow_errors(workflow)
      DataFlow::Check.for_workflow(workflow, project: @workflow.scope, run_input_asset_ids: [], **Triggers::OutputCatalog.check_options(workflow)).errors
    end

    def check_data_flow!(before, body)
      known = before.map { |issue| [ issue.code, issue.message ] }
      created = (data_flow_errors(@workflow) + data_flow_errors(body)).reject { |issue| known.include?([ issue.code, issue.message ]) }
      return if created.empty?

      raise Invalid, "This selection can't be made a loop: #{created.map(&:message).first(3).join(' ')}"
    end

    def create_body(plan)
      body = @workflow.scope.workflows.new(name: "#{@workflow.name} / #{@name}", config: body_config(plan), runner_id: @workflow.runner_id)
      Versions.save!(body, actor: Versions::Actor.ui(@user), metadata: { "loop_of" => @workflow.id }) do
        body.save!
        copy_steps(body, plan)
      end
      body
    end

    def body_config(plan)
      rows = plan.body_inputs.map { |input| input.slice(:name, :label, :type, :required).stringify_keys }
      @workflow.linked_config.except("inputs").merge("inputs" => rows)
    end

    def copy_steps(body, plan)
      @copies = {}
      ordered(plan.body_steps).each_with_index do |entry, index|
        @copies[entry[:key]] = copy_step(body, entry, @all.fetch(entry[:source_step_id]), index + 1).id
      end
    end

    def ordered(entries)
      by_key = entries.index_by { |entry| entry[:key] }
      done = []
      visiting = Set.new
      visit = lambda do |entry|
        next if done.include?(entry)
        raise Invalid, "#{entry[:name]} is part of a cycle, so the loop body can't be ordered." unless visiting.add?(entry[:key])

        key_refs(entry).each { |key| visit.call(by_key[key]) if by_key.key?(key) }
        done << entry
      end
      entries.each { |entry| visit.call(entry) }
      done
    end

    def key_refs(entry)
      texts = [ entry[:instructions] ] + entry[:sub_steps].map { |sub| sub[:instructions] }
      Modules::Composite.each_string(entry[:kind_config]["arguments"]) { |text| texts << text } if entry[:kind_config]["arguments"]
      tokens = texts.compact.flat_map { |text| text.scan(KEY_TOKEN).map(&:first) }
      bound = Modules::PortBindings.output_step_refs(entry[:port_bindings]).map(&:to_s)
      entry[:depends_on] + entry.fetch(:branch_dependencies, {}).keys + tokens + bound
    end

    def copy_step(body, entry, source, position)
      attrs = source.attributes.slice(*COPIED_FIELDS).merge(
        "name" => entry[:name], "kind" => entry[:kind], "position" => position, "kind_config" => entry[:kind_config].deep_dup,
        "instructions" => keyed(entry[:instructions]), "canvas_position" => entry[:position],
        "depends_on_step_ids" => entry[:depends_on].map { |key| @copies.fetch(key) }
      )
      attrs["kind_config"]["arguments"] = Modules::Composite.map_strings(attrs["kind_config"]["arguments"]) { |text| keyed(text) } if attrs["kind_config"]["arguments"].is_a?(Hash)
      if entry.key?(:port_bindings)
        attrs["port_bindings"] = Modules::PortBindings.remap(entry[:port_bindings]) { |key| @copies.fetch(key.to_s) }
      end
      if entry.key?(:branch_dependencies)
        attrs["branch_dependencies"] = entry[:branch_dependencies].to_h { |key, branch| [ @copies.fetch(key).to_s, branch ] }
      end
      step = body.steps.create!(attrs.merge(Versions::Snapshots::Workflow::STEP_REFERENCES.keys.index_with { |list| source.public_send(list) }))
      entry[:sub_steps].each_with_index do |sub, index|
        step.sub_steps.create!(name: sub[:name], instructions: keyed(sub[:instructions]), position: index + 1, required: sub[:required])
      end
      step
    end

    def keyed(text)
      return text if text.blank?

      InstructionReferences.rewrite_tokens(text) do |type, body, _token|
        key, file = body.split(":", 2)
        next unless @copies.key?(key) && ((type == "output" && file) || (type == "step" && file.nil?))

        type == "output" ? "{{output:#{@copies[key]}:#{file}}}" : "{{step:#{@copies[key]}}}"
      end
    end

    def add_node(plan, body)
      config = plan.node[:kind_config].deep_dup
      config["workflow_id"] = body.id
      config["collect"] = config["collect"].map { |entry| entry.merge("step_key" => @copies.fetch(entry["step_key"]).to_s) }
      @workflow.steps.create!(name: @name, kind: "run_workflow", kind_config: config, canvas_position: plan.node[:position],
                              depends_on_step_ids: plan.dependencies)
    end

    def repoint!(plan, node)
      plan.repoints.group_by { |row| row[:reader_step_id] }.each do |reader_id, rows|
        reader = @all.fetch(reader_id)
        moved = rows.map { |row| row[:from][/\Adepends_on:(\d+)\z/, 1]&.to_i }.compact
        outputs = rows.filter_map { |row| row[:from].match(/\Aoutput:(\d+):(.+)\z/) { |m| [ [ m[1].to_i, m[2] ], row[:to].delete_prefix("output:node:") ] } }.to_h
        attrs = { depends_on_step_ids: (reader.depends_on_step_ids - moved + [ node.id ]).uniq,
                  instructions: repointed(reader.instructions, node, outputs) }
        config = reader.kind_config.deep_dup
        if reader.action? && config["arguments"].is_a?(Hash)
          config["arguments"] = Modules::Composite.map_strings(config["arguments"]) { |text| repointed(text, node, outputs) }
          attrs[:kind_config] = config
        end
        attrs[:port_bindings] = repointed_bindings(reader.port_bindings, node, outputs) if reader.port_bindings.is_a?(Hash)
        reader.sub_steps.reject(&:deleted?).each { |sub| sub.update!(instructions: repointed(sub.instructions, node, outputs)) }
        reader.update!(attrs)
      end
    end

    def repointed(text, node, outputs)
      return text if text.blank?

      InstructionReferences.rewrite_tokens(text) do |type, body, _token|
        id, file = body.split(":", 2)
        list = outputs[[ id.to_i, file ]] if type == "output" && id.match?(InstructionReferences::ID)
        "{{output:#{node.id}:#{list}}}" if list
      end
    end

    def repointed_bindings(bindings, node, outputs)
      bindings.transform_values do |binding|
        output = binding["output"] if binding.is_a?(Hash)
        list = outputs[[ output["step"].to_i, output["file"].to_s ]] if output.is_a?(Hash)
        list ? binding.merge("output" => output.merge("step" => node.id, "file" => list)) : binding
      end
    end

    def check_body_name!
      name = "#{@workflow.name} / #{@name}"
      taken = Workflow.active.not_drafts.exists?(scope_type: @workflow.scope_type, scope_id: @workflow.scope_id, name: name)
      raise Invalid, "A workflow named #{name} already exists in this project. Pick another name for the loop." if taken
    end

    def load_steps!
      ids = parse_ids
      @all = @workflow.steps.not_deleted.includes(:sub_steps, :resource_links).reorder(:position).to_a.index_by(&:id)
      missing = ids - @all.keys
      raise Invalid, "Steps #{missing.join(', ')} are not in this workflow. Save the workflow first, then pick again." if missing.any?

      @list_binding = items_binding
      producer = @list_binding.dig("output", "step")
      if producer && ids.delete(producer)
        @warnings << "#{@all[producer].name} gives the loop its list, so it stays outside the loop."
      end
      raise Invalid, "Pick at least one step besides the one that gives the list." if ids.empty?

      @selected = ids.to_set
      @steps = @all.values.select { |step| @selected.include?(step.id) }
      @steps.each { |step| refuse_kind!(step) }
    end

    def parse_ids
      requested = @requested.map(&:to_s)
      raise Invalid, "The Start node can't go in a loop. Leave it out." if requested.any? { |id| id.match?(/\Astart/i) }
      raise Invalid, "Save the workflow first: #{requested.find { |id| !id.match?(/\A[1-9]\d*\z/) }.truncate(40)} is not a saved step." unless requested.all? { |id| id.match?(/\A[1-9]\d*\z/) }

      ids = requested.map(&:to_i)
      raise Invalid, "Pick at least one step." if ids.empty?
      raise Invalid, "Pick each step once." if ids.uniq.size != ids.size
      raise Invalid, "A loop body holds at most #{Modules::Composite::MAX_STEPS} steps; you picked #{ids.size}." if ids.size > Modules::Composite::MAX_STEPS

      ids
    end

    def items_binding
      if @items["context"].is_a?(String)
        raise Invalid, "Say what to repeat over: a .json file of an earlier step or a value of the run." unless @items["context"].match?(Step::CONTEXT_KEY_FORMAT)

        { "context" => @items["context"] }
      elsif @items["step_id"].to_s.match?(/\A[1-9]\d*\z/) && @items["file"].is_a?(String)
        producer = @all[@items["step_id"].to_i]
        raise Invalid, "The list to repeat comes from step #{@items['step_id']}, which is not in this workflow." unless producer

        require_output!(producer, @items["file"])
        check_list_type!(producer, @items["file"])
        { "output" => { "step" => producer.id, "file" => @items["file"] } }
      else
        raise Invalid, "Say what to repeat over: a .json file of an earlier step or a value of the run."
      end
    end

    def check_list_type!(producer, file)
      type = producer.action? ? Nodes::Contract.output_type(producer.kind_config, file) : nil
      return if type.nil? || type == Modules::PortTypes::FILE || type == Modules::PortTypes::RECORD

      raise Invalid, "#{producer.name} gives #{Modules::PortTypes.friendly(type)}, not a list of records, so the loop can't repeat over it."
    end

    def refuse_kind!(step)
      raise Invalid, "#{step.name} is a Wrapper action, which a loop can't hold. Leave it out." if step.action? && step.kind_config["target"] == "wrapper"
      raise Invalid, "#{step.name} already repeats a workflow, and loops don't nest. Leave it out." if ForEach.present?(step.kind_config)
      raise Invalid, "#{step.name} runs another workflow, which a loop body can't hold yet. Leave it out." if step.kind_run_workflow?
    end

    def check_boundary!
      @steps.each do |step|
        outside = step.branch_dependencies.to_h.keys.map(&:to_i).reject { |id| @selected.include?(id) }.first
        if outside
          raise Invalid, "#{step.name} runs on a branch of #{@all[outside]&.name || 'a Condition'}, which stays outside the loop. " \
                         "Select that Condition too, or leave #{step.name} out."
        end

        partly = step.composite.is_a?(Hash) && @all.values.any? { |other| !@selected.include?(other.id) && same_instance?(step, other) }
        raise Invalid, "#{step.name} is part of a block that is only partly selected. Select all of its steps, or none." if partly
      end
      @all.each_value do |reader|
        next if @selected.include?(reader.id)

        inside = reader.branch_dependencies.to_h.keys.map(&:to_i).find { |id| @selected.include?(id) }
        if inside
          raise Invalid, "#{reader.name} runs on a branch of #{@all[inside].name}, which would move into the loop. " \
                         "Select #{reader.name} too, or leave #{@all[inside].name} out."
        end
      end
    end

    def same_instance?(step, other)
      instance = step.composite["instance"]
      instance.present? && other.composite.is_a?(Hash) && other.composite["instance"] == instance
    end

    def check_cycle!
      between = Set.new
      loop do
        grown = @all.values.select do |step|
          !@selected.include?(step.id) && !between.include?(step.id) &&
            step.depends_on_step_ids.any? { |id| @selected.include?(id) || between.include?(id) }
        end
        break if grown.empty?

        between.merge(grown.map(&:id))
      end
      @steps.each do |step|
        via = step.depends_on_step_ids.find { |id| between.include?(id) }
        next unless via

        raise Invalid, "#{@all[via].name} runs between steps of the loop, so the loop would wait for itself. Select #{@all[via].name} too, or leave out the steps around it."
      end
    end

    def assign_keys
      taken = Set.new
      @keys = @steps.to_h do |step|
        key = first_free(slug_of(step.name, "_", fallback: "step")[0, 60]) { |candidate| taken.include?(candidate) }
        taken << key
        [ step.id, key ]
      end
    end

    def check_governance!
      @steps.each do |step|
        next unless step.action? && Actions::Effect.needs_approval?(step.kind_config["effect"])

        approvals = step.depends_on_step_ids.filter_map { |id| @all[id] }.select { |dep| Actions::Governance.blocking_approval?(dep) }
        next if approvals.any? { |dep| @selected.include?(dep.id) }

        left_out = approvals.map(&:name).first
        raise Invalid, "Include the approval step #{left_out} in the loop: #{step.name} (#{step.kind_config['effect']}) must run after it." if left_out

        raise Invalid, "#{step.name} (#{step.kind_config['effect']}) has no approval step before it, so it can't be put in a loop."
      end
    end

    def check_outside_sends!
      @all.each_value do |send|
        next if @selected.include?(send.id) || !send.action? || !Actions::Effect.needs_approval?(send.kind_config["effect"])

        approvals = send.depends_on_step_ids.filter_map { |id| @all[id] }.select { |dep| Actions::Governance.blocking_approval?(dep) }
        moving = approvals.find { |dep| @selected.include?(dep.id) }
        next unless moving && approvals.all? { |dep| @selected.include?(dep.id) }

        raise Invalid, "#{send.name} (#{send.kind_config['effect']}) must run after the approval #{moving.name}, which would move into the loop. " \
                       "Select #{send.name} too, or leave #{moving.name} out."
      end
    end

    def body_step(step)
      if step.aws_oidc_role_ids.any? || @workflow.base_aws_oidc_role_ids.any?
        @warnings << "#{step.name} assumes an AWS role. The copy runs as another workflow and step, so update the role's trust policy " \
                     "for the new subject (workflow:<body id>:step:<step id>) before the loop runs."
      end
      entry = { source_step_id: step.id, key: @keys.fetch(step.id), name: step.name, kind: step.kind.to_s,
                instructions: rewrite(step, step.instructions), kind_config: config_for(step),
                depends_on: depends_on_keys(step) }
      entry[:port_bindings] = bindings_for(step) if step.port_bindings.is_a?(Hash)
      entry[:branch_dependencies] = step.branch_dependencies.to_h.transform_keys { |id| @keys.fetch(id.to_i) } if step.branch_dependencies.present?
      entry[:sub_steps] = step.sub_steps.reject(&:deleted?).sort_by { |sub| [ sub.position, sub.id ] }.map do |sub|
        { name: sub.name, instructions: rewrite(step, sub.instructions), required: sub.required }
      end
      entry
    end

    def config_for(step)
      config = step.kind_config.deep_dup
      return config unless step.action? && config["arguments"].is_a?(Hash)

      config["arguments"] = Modules::Composite.map_strings(config["arguments"]) { |text| rewrite(step, text) }
      config
    end

    def depends_on_keys(step)
      step.depends_on_step_ids.filter_map do |id|
        next @keys[id] if @keys.key?(id)

        @dependencies << id if @all.key?(id)
        nil
      end
    end

    def bindings_for(step)
      step.port_bindings.transform_values do |binding|
        next binding unless binding.is_a?(Hash)

        if binding["output"].is_a?(Hash)
          output_binding(step, binding)
        elsif binding["context"].is_a?(String)
          { "context" => read_context(step, binding["context"]) }
        else
          binding
        end
      end
    end

    def output_binding(step, binding)
      id = binding["output"]["step"].to_i
      file = binding["output"]["file"].to_s
      return binding.merge("output" => binding["output"].merge("step" => @keys[id])) if @keys.key?(id)

      { "context" => "input.#{input_for(step, producer_of(step, id), file)}" }
    end

    def rewrite(step, text)
      return text if text.blank?

      text = text.gsub(CONTEXT_TOKEN) { "{{context:#{read_context(step, Regexp.last_match(1))}}}" }
      InstructionReferences.rewrite(text) { |ref| token_for(step, ref) }
    end

    def token_for(step, ref)
      return nil unless ref.valid? && %w[output step].include?(ref.type) && ref.id.match?(InstructionReferences::ID)

      id = ref.id.to_i
      return (ref.type == "output" ? "{{output:#{@keys[id]}:#{ref.name}}}" : "{{step:#{@keys[id]}}}") if @keys.key?(id)

      producer = producer_of(step, id)
      if ref.type == "step"
        @warnings << "#{step.name} mentioned #{producer.name}, which is not in the loop; it now says its name."
        return producer.name.to_s.delete("{}")
      end
      if @list_binding.dig("output", "step") == id && @list_binding.dig("output", "file") == ref.name
        raise Invalid, "#{step.name} reads the whole list; the loop gives it one item."
      end

      "{{context:input.#{input_for(step, producer, ref.name)}}}"
    end

    def producer_of(step, id)
      @all[id] || raise(Invalid, "#{step.name} mentions a step (#{id}) that no longer exists in this workflow. Fix or remove that reference, then make the loop.")
    end

    def read_context(step, key)
      return key if key.match?(PERIOD_KEY)

      raise Invalid, "#{step.name} reads #{key} from the start of the run; a loop body is handed run inputs and the period only." unless key.start_with?("input.")
      raise Invalid, "#{step.name} reads the whole list; the loop gives it one item." if @list_binding["context"] == key

      name = key.split(".")[1]
      declared = RunInputs.declared(@workflow).find { |input| input.name == name }
      raise Invalid, "#{step.name} reads input.#{name}, but this workflow has no run input #{name}." unless declared

      @inputs[name] ||= { name: name, label: declared.label, type: declared.type, required: true, bound_to: { "context" => "input.#{name}" } }
      key
    end

    def input_for(step, producer, file)
      source = { "output" => { "step" => producer.id, "file" => file } }
      existing = @inputs.values.find { |input| input[:bound_to] == source }
      return existing[:name] if existing

      require_output!(producer, file)
      type = input_type(step, producer, file)
      name = first_free(slug_of("#{producer.name} #{file.sub(/\.[^.]*\z/, '')}", "_", fallback: "input")[0, 60]) { |candidate| @inputs.key?(candidate) || candidate == ForEach::ITEM_INPUT }
      @inputs[name] = { name: name, label: "#{producer.name}: #{file}".truncate(RunInputs::LABEL_MAX), type: type, required: true, bound_to: source }
      @dependencies << producer.id
      name
    end

    def input_type(step, producer, file)
      extension = File.extname(file).downcase
      if producer.kind_run_workflow? && ForEach.present?(producer.kind_config) && CollectedOutput.declared_names(producer.kind_config).include?(file)
        raise Invalid, "#{step.name} reads #{file} from #{producer.name}, which is a list; a loop body is handed one record, not a list."
      end
      if extension == ForEach::JSON_FILE
        @warnings << "#{step.name} reads #{file} from #{producer.name}; the loop hands it over as a record of at most 4 KB."
        return Modules::PortTypes::RECORD
      end
      return Modules::PortTypes::STRING if TEXT_FILES.include?(extension)

      raise Invalid, "#{step.name} reads #{file} from #{producer.name}. A loop can be handed text and .json files only."
    end

    def declared_outputs(step)
      step.action? ? [ step.kind_config["output_name"] ] : step.output_specs.map(&:name)
    end

    def require_output!(step, file)
      return if step.kind_run_workflow? || declared_outputs(step).include?(file)

      raise Invalid, "#{step.name} does not declare an output #{file}."
    end

    def collect_outputs!
      @all.each_value do |reader|
        next if @selected.include?(reader.id)

        reader.depends_on_step_ids.select { |id| @selected.include?(id) }.each do |id|
          repoint(reader, "depends_on:#{id}", "depends_on:node")
        end
        refuse_workflow_reader!(reader) if reader.kind_run_workflow?
        each_read(reader) do |id, file, type, expected|
          raise Invalid, "#{reader.name} mentions #{@all[id].name}, which would move into the loop. Leave #{@all[id].name} out." if type == "step"

          collect(reader, id, file, expected)
        end
      end
    end

    def refuse_workflow_reader!(reader)
      moved = ForEach.output_step_refs(reader.kind_config.to_h).map(&:to_i).find { |id| @selected.include?(id) }
      return unless moved

      raise Invalid, "#{reader.name} hands #{@all[moved].name}'s output to a workflow it runs, and a loop turns that output into a list, " \
                     "which a run input can't take. Select #{reader.name} too, or leave #{@all[moved].name} out."
    end

    def collect(reader, id, file, expected)
      step = @all.fetch(id)
      require_output!(step, file)
      node_file = "#{COLLECT_FOLDER}/#{file}#{CollectedOutput::LIST_SUFFIX}"
      check_list_port!(reader, step, file, node_file, expected)
      entry = { step_key: @keys.fetch(id), output_name: file }
      @collects << entry unless @collects.include?(entry)
      repoint(reader, "output:#{id}:#{file}", "output:node:#{node_file}")
    end

    def check_list_port!(reader, step, file, node_file, expected)
      return unless expected

      verdict = Modules::PortTypes.check(CollectedOutput.list_type(node_file), expected, file: node_file)
      return if verdict.ok

      raise Invalid, "#{reader.name} reads #{file} from #{step.name}, which a loop turns into a list. #{verdict.reason}"
    end

    def block_argument_type(reader, argument)
      ref = reader.kind_config["block"]
      return unless ref.is_a?(String)

      entry = (@registry ||= Modules::Registry.new(@workflow.scope)).block(ref)
      entry.config&.dig("properties", argument, "x-type") if entry.manifest
    rescue Modules::Registry::Unknown
      nil
    end

    def manifest_port_type(reader, port)
      return unless reader.composite.is_a?(Hash)

      manifest = Modules::Composite.manifest_for(@workflow.scope, reader.composite["ref"])
      declared = manifest&.ports&.dig("in", port)
      declared.is_a?(Hash) ? declared["type"] : declared
    end

    def repoint(reader, from, to)
      row = { reader_step_id: reader.id, from: from, to: to }
      @repoints << row unless @repoints.include?(row)
    end

    # Yields [step id, file or nil, "output" | "step", the type the reader's port or block argument expects, or nil] for each
    # reference of an unselected reader to a selected step.
    def each_read(reader)
      Hash(reader.kind_config["arguments"]).each do |argument, value|
        ref = InstructionReferences.scan(value).first if value.is_a?(String)
        next unless ref&.valid? && ref.type == "output" && ref.text == value && ref.id.match?(InstructionReferences::ID) && @selected.include?(ref.id.to_i)

        yield ref.id.to_i, ref.name, "output", block_argument_type(reader, argument.to_s)
      end if reader.action?
      texts = [ reader.instructions ] + reader.sub_steps.reject(&:deleted?).map(&:instructions)
      Modules::Composite.each_string(reader.kind_config["arguments"]) { |text| texts << text } if reader.action?
      texts.compact.each do |text|
        InstructionReferences.scan(text).each do |ref|
          next unless ref.valid? && %w[output step].include?(ref.type) && ref.id.match?(InstructionReferences::ID) && @selected.include?(ref.id.to_i)

          yield ref.id.to_i, ref.name, ref.type, nil
        end
      end
      reader.port_bindings.to_h.each do |port, binding|
        output = binding["output"] if binding.is_a?(Hash)
        yield output["step"].to_i, output["file"].to_s, "output", manifest_port_type(reader, port) if output.is_a?(Hash) && @selected.include?(output["step"].to_i)
      end
    end

    def finish(body)
      inputs = [ { name: ForEach::ITEM_INPUT, label: "Item", type: Modules::PortTypes::RECORD, required: true, bound_to: nil } ] + @inputs.values
      raise Invalid, "A loop collects at most #{Step::RUN_WORKFLOW_COLLECT_MAX} outputs; this selection has #{@collects.size} read outside." if @collects.size > Step::RUN_WORKFLOW_COLLECT_MAX

      @dependencies << @list_binding.dig("output", "step") if @list_binding["output"]
      for_each = ForEach.normalize({ "items" => @list_binding, "item_key" => @item_key }.compact)
      node_inputs = @inputs.values.to_h { |input| [ input[:name], input[:bound_to] ] }
      kind_config = { "inputs" => node_inputs, "collect" => @collects.map { |entry| entry.stringify_keys }, "for_each" => for_each }
      validate!(kind_config, inputs)
      Plan.new(body_steps: body.each { |entry| entry[:position] = relative_position(entry[:source_step_id]) },
               body_inputs: inputs, node: { kind_config: kind_config, position: centre }, collects: @collects,
               dependencies: @dependencies.to_a.sort, repoints: @repoints, warnings: @warnings)
    end

    def validate!(kind_config, inputs)
      rows = inputs.map { |input| input.slice(:name, :label, :type, :required).stringify_keys }
      found = ForEach.errors(kind_config["for_each"]) + RunInputs.declaration_errors(rows) + Modules::PortBindings.errors(kind_config["inputs"])
      raise Invalid, "This selection can't be made a loop: #{found.to_sentence}" if found.any?
    end

    def positions
      @positions ||= @steps.to_h { |step| [ step.id, step.canvas_position ] }.select { |_, point| point.is_a?(Hash) }
    end

    def relative_position(id)
      point = positions[id]
      return nil unless point

      left = positions.values.map { |p| p["x"].to_f }.min
      top = positions.values.map { |p| p["y"].to_f }.min
      { "x" => (point["x"].to_f - left).round, "y" => (point["y"].to_f - top).round }
    end

    def centre
      return { "x" => 0, "y" => 0 } if positions.empty?

      xs = positions.values.map { |p| p["x"].to_f }
      ys = positions.values.map { |p| p["y"].to_f }
      { "x" => ((xs.min + xs.max) / 2).round, "y" => ((ys.min + ys.max) / 2).round }
    end
  end
end
