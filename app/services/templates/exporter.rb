# frozen_string_literal: true

module Templates
  # Turns a working project — or some of its workflows — into a template
  # package (design §6.2). Fails closed: anything that cannot be carried
  # faithfully aborts the export with a named reason instead of being dropped,
  # because a package that validates but behaves differently from its source
  # is worse than no package.
  #
  # What never leaves: secret values (only names), integration credentials,
  # repository identities, webhook secrets, cards, comments, runs, and the ids
  # of every row (a package names rows by key, and an installed dependency by
  # its package). The REST connectors, types, capabilities and blocks the
  # exported workflows use are exported with them, renamed into this
  # namespace; the ones an install of another package created are not
  # exported but required.
  class Exporter
    ExportError = Class.new(StandardError) do
      attr_reader :errors

      def initialize(errors)
        @errors = errors
        super(errors.join("; "))
      end
    end

    Result = Struct.new(:package, :template_yaml, :notes, keyword_init: true)

    CONFIG_ITEM_REF = /config_item:([A-Z][A-Z0-9_]*)/
    STEP_SETTINGS = Installer::STEP_SETTINGS
    BUILTIN_NAMESPACE = Packages::SectionCheck::RESERVED_NAMESPACE
    V2_FEATURES = %i[run_inputs port_bindings block_instances action_targets approval_settings input_reads logic_nodes].freeze
    ConnectorEntry = Struct.new(:record, :key, :used_operation_ids)
    ModuleEntry = Struct.new(:definition, :ref)
    ResourceNamer = Struct.new(:agent_key, :row_key, :operation) do
      def agent(id) = agent_key.call(id)
      def row(kind, id) = row_key.call(kind, id)
      def rest_operation(id) = operation.call(id)
    end

    # @param workflow_ids [Array<Integer>, nil] nil exports every workflow, [] none
    # @param agent_ids / skill_ids [Array<Integer>] exported even when no workflow uses them —
    #   how an agent or skill template is made
    # @param api_connector_ids / module_definition_ids [Array<Integer>] exported even when no workflow uses them. Whatever a
    #   workflow, block or composite needs is added on its own.
    # @param public_catalog [Boolean] false for a package that stays in a company's private catalog, which may require
    #   other private packages
    # @param version [Integer] the package version; a public export is always the first, and the repository's CI bumps it
    def initialize(project:, namespace:, slug:, name:, workflow_ids: nil, agent_ids: [], skill_ids: [], include_board: true,
                   include_assets: false, summary: nil, api_connector_ids: [], module_definition_ids: [], public_catalog: true,
                   version: 1, reviewer_labels: {})
      @project = project
      @reviewer_labels = ReviewerLabels.clean(reviewer_labels)
      @version = version
      @namespace = namespace
      @slug = slug
      @name = name
      @summary = summary
      @workflow_ids = workflow_ids
      @agent_ids = Array(agent_ids)
      @skill_ids = Array(skill_ids)
      @api_connector_ids = Array(api_connector_ids)
      @module_definition_ids = Array(module_definition_ids)
      @public_catalog = public_catalog
      @include_board = include_board
      @include_assets = include_assets
      @errors = []
      @notes = []
      @files = {}
      @keys = Hash.new { |h, k| h[k] = {} } # section → record id → key
      @config_item_names_used = Set.new
      @connector_secret_names = Set.new
      @connectors = {}
      @modules = {}
      @ref_map = {}
      @dependencies = {}
      @v2 = false
    end

    def call
      definition = build_definition
      @errors.concat(ExportScan.secret_errors(@project, definition, @files))
      scan_v2(definition) if @v2
      raise ExportError, @errors if @errors.any?

      package = Package.new(definition: definition, files: @files)
      Validator.validate!(package, public_catalog: @public_catalog)
      Result.new(package: package, template_yaml: definition.to_yaml.delete_prefix("---\n"), notes: @notes)
    rescue Validator::InvalidPackage => e
      raise ExportError, e.errors
    end

    # True when the workflow uses something only format 2 can carry; one such workflow makes the whole package v2.
    def needs_v2?(workflow, steps)
      V2_FEATURES.any? { |feature| send(:"uses_#{feature}?", workflow, steps) }
    end

    private

    def scan_v2(definition)
      @notes.concat(ExportScan.project_specific_notes(definition))
    end

    def uses_run_inputs?(workflow, _steps) = workflow.config.to_h["inputs"].present?

    def uses_port_bindings?(_workflow, steps) = steps.any? { |step| !step.port_bindings.nil? }

    def uses_block_instances?(_workflow, steps) = steps.any? { |step| exportable_block_ref(step.composite.to_h["ref"]) }

    def uses_action_targets?(_workflow, steps)
      steps.any? { |step| step.action? && Actions::PortableTargets::NAMES.key?(step.kind_config.to_h["target"]) }
    end

    def uses_approval_settings?(_workflow, steps)
      steps.any? { |step| step.kind_approval? && (step.kind_config.to_h["reviewers"].present? || step.kind_config.to_h["notify"] == false) }
    end

    def uses_logic_nodes?(_workflow, steps) = steps.any? { |step| step.kind_run_workflow? || step.branch_dependencies.present? }

    def uses_input_reads?(_workflow, steps) = steps.any? { |step| Actions::PortableTargets.reads_run_inputs?(step) }

    # The ref when a package can carry the block (a built-in one, or a project block that exports), else nil.
    def exportable_block_ref(ref)
      namespace, slug, version = ref.is_a?(String) ? Modules::Manifest.split_ref(ref) : nil
      return unless namespace
      return ref if namespace == BUILTIN_NAMESPACE

      definition = ModuleDefinition.for_project(@project).find_by(kind: "block", namespace: namespace, slug: slug, version: version)
      ref if definition && exportable?(definition, "block #{ref}", "", record_error: false)
    end

    def build_definition
      @v2 = workflows_scope.any? { |workflow| needs_v2?(workflow, workflow.steps.not_deleted.to_a) }
      definition = { "format_version" => @v2 ? 2 : Package::FORMAT_VERSION, "namespace" => @namespace, "slug" => @slug,
                     "version" => @version, "name" => @name }
      definition["summary"] = @summary if @summary.present?
      workflows = export_workflows
      @agent_ids.each { |id| agent_key(id, "agent #{id}") }
      @skill_ids.each { |id| skill_key(id, "skill #{id}") }
      collect_requested_rest_and_modules
      modules = export_modules
      api_connectors = export_api_connectors
      definition["board"] = export_board if @include_board && @project.board
      definition["agents"] = @agents.values if @agents.any?
      definition["skills"] = @skills.values if @skills.any?
      definition["mcp_servers"] = @servers.values if @servers.any?
      definition["tools"] = @tools.values if @tools.any?
      definition["assets"] = @assets.values if @assets.any?
      definition["api_connectors"] = api_connectors if api_connectors.any?
      definition["modules"] = modules if modules.any?
      definition["workflows"] = workflows if workflows.any?
      triggers = export_triggers
      definition["triggers"] = triggers if triggers.any?
      variables, secrets = export_config_items
      definition["variables"] = variables if variables.any?
      requires = export_requires(secrets, triggers)
      definition["requires"] = requires if requires.any?
      definition
    end

    # ---- workflows --------------------------------------------------------

    # The workflows asked for, then the ones they run (a Run a workflow step names its body by key in the package, so the
    # body travels with it). A body the project can't give is reported where the step names it.
    def workflows_scope
      @workflows_scope ||= begin
        scope = project_workflows
        selected = (@workflow_ids ? scope.where(id: @workflow_ids) : scope).to_a
        add_run_workflow_bodies(selected)
      end
    end

    def project_workflows = @project.workflows.active.not_drafts.order(:id)

    def add_run_workflow_bodies(workflows)
      pending = workflows.dup
      while (workflow = pending.shift)
        run_workflow_body_ids(workflow).each do |id|
          next if workflows.any? { |known| known.id == id }

          body = project_workflows.find_by(id: id) or next
          @notes << "#{body.name} was added because #{workflow.name} runs it."
          workflows << body
          pending << body
        end
      end
      workflows
    end

    def run_workflow_body_ids(workflow)
      workflow.steps.not_deleted.select(&:kind_run_workflow?).filter_map { |step| step.kind_config.to_h["workflow_id"] }.select { |id| id.is_a?(Integer) }.uniq
    end

    def export_workflows
      @agents = {}
      @skills = {}
      @servers = {}
      @tools = {}
      @assets = {}
      @config_item_ids = Set.new
      @repository_ids = Set.new
      @attached_integration_ids = Set.new

      workflows_scope.map do |workflow|
        key = key_for("workflows", workflow.id, workflow.name)
        base = base_resources(workflow)
        {
          "key" => key, "name" => workflow.name, "description" => workflow.description,
          "budget_cents" => workflow.budget_cents,
          "run_inputs" => (workflow.config.to_h["inputs"].presence if @v2),
          "base" => {
            "tools" => base[:tools].filter_map { |id| tool_key(id, "workflow #{workflow.name} base") },
            "skills" => base[:skills].filter_map { |id| skill_key(id, "workflow #{workflow.name} base") },
            "mcp_servers" => base[:mcp_servers].filter_map { |id| server_key(id, "workflow #{workflow.name} base") },
            "assets" => base[:assets].filter_map { |id| asset_key(id, "workflow #{workflow.name} base") },
            "config_items" => base[:config_items].filter_map { |id| config_item_name(id, "workflow #{workflow.name} base") },
            "repositories" => base[:repositories].filter_map { |id| repository_key(id) }
          }.reject { |_, v| v.empty? },
          "steps" => export_steps(workflow)
        }.compact.reject { |k, v| k == "base" && v.empty? }
      end
    end

    # inherit_all_project_resources is flattened: the installed workflow gets
    # exactly what this project had, not whatever the target project contains.
    def base_resources(workflow)
      if workflow.inherit_all_project_resources
        @notes << "Workflow #{workflow.name} inherited every project resource; the export lists them explicitly."
        {
          tools: Tool.for_project(@project).not_deleted.where(scope: @project).pluck(:id),
          skills: @project.skills.pluck(:id), mcp_servers: @project.mcp_servers.pluck(:id),
          assets: [], config_items: @project.config_items.pluck(:id), repositories: @project.repositories.pluck(:id)
        }
      else
        { tools: workflow.base_tool_ids, skills: workflow.base_skill_ids, mcp_servers: workflow.base_mcp_server_ids,
          assets: workflow.base_asset_ids, config_items: workflow.base_config_item_ids,
          repositories: workflow.base_repository_ids }
      end
    end

    def export_steps(workflow)
      steps = workflow.steps.not_deleted.includes(:resource_links).order(:position).to_a
      note_aws_oidc_roles(workflow, steps)
      note_integrations(workflow, steps)
      step_keys = steps.to_h { |step| [ step.id, key_for("steps:#{workflow.id}", step.id, step.name) ] }
      instances = {}
      steps.map do |step|
        where = "workflow #{workflow.name} step #{step.name}"
        block = @v2 ? v2_block(step, instances, where) : {}
        keep_ports = block.key?("composite")
        entry = { "key" => step_keys[step.id], "name" => step.name,
                  "instructions" => export_instructions(keep_ports ? step.instructions : with_ports(step, step.instructions, whole: false, where: where, agent: true), step_keys, where) }
        entry["agent"] = agent_key(step.agent_id, where) if step.agent_id
        entry["tools"] = step.tool_ids.filter_map { |id| tool_key(id, where) }
        entry["skills"] = step.skill_ids.filter_map { |id| skill_key(id, where) }
        entry["mcp_servers"] = step.mcp_server_ids.filter_map { |id| server_key(id, where) }
        entry["assets"] = step.asset_ids.filter_map { |id| asset_key(id, where) }
        entry["config_items"] = step.config_item_ids.filter_map { |id| config_item_name(id, where) }
        entry["repositories"] = step.repository_ids.filter_map { |id| repository_key(id) }
        entry["depends_on"] = step.depends_on_step_ids.filter_map do |id|
          step_keys[id] || unresolved("#{where} depends on a step outside this workflow")
        end
        STEP_SETTINGS.each { |field| entry[field] = step.public_send(field) }
        entry["on_failure"] = entry["on_failure"].to_s
        entry["skip_policy"] = entry["skip_policy"].to_s
        entry["kind"] = entry["kind"].to_s
        entry.delete("kind") if entry["kind"] == "agent"
        entry["kind_config"] = export_action_config(keep_ports ? step.kind_config : ported_config(step, where), step_keys, where) if step.action?
        entry["kind_config"] = approval_config(step) if step.kind_approval?
        entry["kind_config"] = export_run_workflow_config(step, step_keys, where) if step.kind_run_workflow?
        entry["branch_dependencies"] = export_branches(step, step_keys, where) if step.branch_dependencies.present?
        if @v2
          entry.merge!(block)
          entry["port_bindings"] = export_bindings(step, step_keys, where) if keep_ports && !step.port_bindings.nil?
        else
          refuse_data_target(step, where)
          refuse_run_inputs(step, where)
          collect_composite_ref(step, where)
        end
        entry.delete("kind_config") if entry["kind_config"].blank?
        entry["sub_steps"] = step.sub_steps.active.order(:position).map do |sub|
          text = step.port_bindings.nil? ? sub.instructions : export_instructions(keep_ports ? sub.instructions : with_ports(step, sub.instructions, whole: false, where: where, agent: true), step_keys, where)
          { "name" => sub.name, "instructions" => text, "required" => sub.required }.compact
        end
        entry.reject { |_, v| v.nil? || v == [] || v == "" }
      end
    end

    # The `composite` entry of a step in a v2 package, or {} (with a note) when its block can't travel; the second case
    # materialises the step's ports as a v1 package does.
    def v2_block(step, instances, where)
      composite = step.composite.to_h
      return {} if composite["ref"].blank?

      if exportable_block_ref(composite["ref"])
        ref = collect_module("block", composite["ref"], where)
        instance = instances[composite["instance"]] ||= "i#{instances.size + 1}"
        { "composite" => { "ref" => ref, "instance" => instance, "node" => composite["node"] } }
      else
        @notes << "#{where} came from the block #{composite['ref']}, which is not available to export; its inputs are written into the step's text."
        {}
      end
    end

    def export_bindings(step, step_keys, where)
      Modules::PortBindings.remap(step.port_bindings) do |id|
        step_keys[Modules::PortBindings.normalize_step(id)] || unresolved("#{where} binds an input to a step outside this workflow")
      end
    end

    def approval_config(step)
      return Approvals::Deciders.portable(step.kind_config) unless @v2

      config = Approvals::Deciders.portable(step.kind_config, keep_notify: true)
      return config if step.kind_config["reviewers"].blank?

      label = @reviewer_labels[step.id] || ReviewerLabels.plain(step.name) || "Reviewer"
      config.merge("reviewer_placeholder" => { "label" => label, "required" => true })
    end

    # An action names its server, Wrapper, REST connector or block by package key or ref, as a step's id lists do; the
    # target is exported with the package (or required from the package that installed it) or the export stops.
    # Agent text never resolves `{{context:key}}`, so a context binding there cannot be written into the package.
    def with_ports(step, text, whole:, where:, agent: false)
      return text if text.nil? || step.port_bindings.nil?

      if agent
        text.scan(Modules::Composite::PORT_TOKEN) do |(name)|
          binding = step.port_bindings[name]
          next unless binding.is_a?(Hash) && binding["context"]

          unresolved("#{where} reads #{binding['context']} from the start of the run, which agent text cannot carry into a package; connect the input to something else first")
          return text
        end
      end

      Modules::PortBindings.materialize(text, step.port_bindings, whole: whole)
    end

    def refuse_run_inputs(step, where)
      refusal = Actions::PortableTargets.input_refusal(step)
      unresolved("#{where}: #{refusal}") if refusal
    end

    def export_branches(step, step_keys, where)
      step.branch_dependencies.to_h.to_h do |id, branch|
        [ step_keys[id.to_i] || unresolved("#{where} branches from a step outside this workflow"), branch ]
      end
    end

    # The body is named by its package key and each collected output by the body step's key; the inputs and the list a For
    # each repeats over read this workflow's steps by key like a block's port bindings do.
    def export_run_workflow_config(step, step_keys, where)
      config = step.kind_config.to_h
      body = run_workflow_body(config["workflow_id"], where)
      exported = config.except("workflow_id", "inputs", "collect", "for_each")
      return exported unless body

      exported["workflow"] = key_for("workflows", body.id, body.name)
      keyed = Workflows::ForEach.remap(config.slice("inputs", "for_each")) do |id|
        step_keys[Modules::PortBindings.normalize_step(id)] || unresolved("#{where} passes an input from a step outside this workflow")
      end
      exported["inputs"] = keyed["inputs"] if config["inputs"].present?
      exported["for_each"] = keyed["for_each"] if config.key?("for_each")
      exported["collect"] = Array(config["collect"]).map { |entry| collected_output(body, entry, where) } if config["collect"].present?
      exported
    end

    def run_workflow_body(id, where)
      return unresolved("#{where}: choose the workflow it runs before exporting") if id.nil?

      workflows_scope.find { |workflow| workflow.id == id } || begin
        name = @project.workflows.find_by(id: id)&.name
        unresolved("#{where}: its workflow #{name ? "#{name} is not available to export" : 'is not in this project'}")
      end
    end

    def collected_output(body, entry, where)
      source = body.steps.not_deleted.find_by(id: entry["step_key"].to_i)
      key = source && key_for("steps:#{body.id}", source.id, source.name)
      key || unresolved("#{where}: it collects an output of a step its workflow no longer has")
      { "step_key" => key, "output_name" => entry["output_name"] }
    end

    def refuse_data_target(step, where)
      refusal = step.action? && Actions::PortableTargets.refusal(step.kind_config)
      unresolved("#{where}: #{refusal}") if refusal
    end

    def ported_config(step, where)
      config = step.kind_config
      return config if step.port_bindings.nil? || !config["arguments"].is_a?(Hash)

      config.merge("arguments" => Actions::OutputInputs.map_strings(config["arguments"]) do |text|
        with_ports(step, text, whole: text.match?(Modules::Composite::WHOLE_PORT), where: where)
      end)
    end

    def export_action_config(config, step_keys, where)
      exported = config.except("mcp_server_id", "tool_id", "api_operation_id")
      exported["arguments"] = export_arguments(config["arguments"], step_keys, where) if config["arguments"].present?
      refuse_http_secret(config, exported, where) if @v2
      exported["block"] = collect_module("block", config["block"], where) || config["block"] if config["block"].present?

      case config["target"]
      when "mcp_tool" then exported.merge("mcp_server" => server_key(config["mcp_server_id"], where))
      when "wrapper" then exported.merge("tool" => tool_key(config["tool_id"], where))
      when "rest_operation" then exported.merge(rest_target(config["api_operation_id"], where) || {})
      else exported
      end
    end

    def refuse_http_secret(config, exported, where)
      return unless config["target"] == "http_request" && config["secret_id"]

      unresolved("#{where}: Read a URL steps that send a secret can't be put in a package yet; remove the secret or keep the step out of the export")
      exported.delete("secret_id")
    end

    # `{{output:<step id>:<name>}}` in the arguments becomes the step's package key.
    def export_arguments(arguments, step_keys, where)
      Actions::FileLinks.package_errors(arguments).each { |message| unresolved("#{where}: #{message}") }
      Actions::OutputInputs.map_strings(arguments) do |text|
        InstructionReferences.rewrite(text) do |ref|
          next nil unless ref.type == "output" && ref.valid?

          key = step_keys[ref.id.to_i]
          next "{{output:#{key}:#{ref.name}}}" if key

          unresolved("#{where} reads an output of a step outside this workflow")
          nil
        end
      end
    end

    # A role's ARN names one customer's AWS account, so a package carries no roles
    # at all, not even by name.
    def note_aws_oidc_roles(workflow, steps)
      return if workflow.base_aws_oidc_role_ids.empty? && steps.all? { |step| step.aws_oidc_role_ids.empty? }

      @notes << "Workflow #{workflow.name} uses AWS roles, which are not exported: attach the installing " \
                "project's own roles after installing it."
    end

    # An integration is an account of the exporting company, so a package carries none. The
    # providers a workflow needs are listed under `requires`, from its tools and its attachments; the
    # installer leaves the list empty and the installing project attaches its own integrations.
    def note_integrations(workflow, steps)
      @attached_integration_ids.merge(workflow.base_integration_ids)
      steps.each { |step| @attached_integration_ids.merge(step.integration_ids) }
      return if workflow.base_integration_ids.empty? && steps.all? { |step| step.integration_ids.empty? }

      @notes << "Workflow #{workflow.name} has integrations attached, which are not exported: attach the " \
                "installing project's own integrations after installing it."
    end

    # References name rows by id; a package names them by key, which the
    # installer maps to the ids it creates. A reference with no key (a company
    # asset, which is not exported) becomes its name in plain text.
    def export_instructions(text, step_keys, where)
      InstructionReferences.rewrite(text) do |ref|
        next nil unless ref.valid?

        case ref.type
        when "step" then (key = step_keys[ref.id.to_i]) ? "{{step:#{key}}}" : "a step outside this workflow"
        when "output" then (key = step_keys[ref.id.to_i]) ? "{{output:#{key}:#{ref.name}}}" : ref.name
        when "asset" then (key = asset_key(ref.id, where)) ? "{{asset:#{key}}}" : Asset.find_by(id: ref.id)&.name.to_s
        when "mcp" then (key = server_key(ref.id, where)) ? "{{mcp:#{key}}}" : MCPServer.find_by(id: ref.id)&.name.to_s
        when "tool" then (key = tool_key(ref.id, where)) ? "{{tool:#{key}}}" : Tool.find_by(id: ref.id)&.name.to_s
        when "skill" then (key = skill_key(ref.id, where)) ? "{{skill:#{key}}}" : Skill.find_by(id: ref.id)&.name.to_s
        # Config items travel by name, as the package lists them.
        when "config_item" then (name = config_item_name(ref.id, where)) ? "{{config_item:#{name}}}" : ""
        end
      end
    end

    # ---- resources --------------------------------------------------------

    def agent_key(id, where)
      agent = @project.agents.find_by(id: id) or return unresolved("#{where}: its agent is not in this project")
      key = key_for("agents", agent.id, agent.name)
      @agents[agent.id] ||= { "key" => key, "name" => agent.name, "title" => agent.title, "icon" => agent.icon,
                              "persona" => agent.persona, "principles" => agent.principles,
                              "communication_style" => agent.communication_style }.compact
      key
    end

    def skill_key(id, where)
      skill = @project.skills.find_by(id: id) or return unresolved("#{where}: skill #{id} is not in this project")
      key = key_for("skills", skill.id, skill.name)
      @skills[skill.id] ||= begin
        registry = skill.registry? && skill.package.present?
        dir = registry ? "snapshots/skills/#{key}" : "skills/#{key}"
        path = registry ? "#{dir}.md" : "#{dir}/SKILL.md"
        @files[path] = skill.content.to_s
        entry = registry ? { "key" => key, "registry" => skill.package, "snapshot" => { "path" => path, "sha256" => sha(path) } } : { "key" => key, "path" => path }
        extra = skill.files.to_h.except("SKILL.md").sort.map do |relative, contents|
          from = "#{dir}/#{relative}"
          @files[from] = contents.to_s
          { "path" => relative, "from" => from }
        end
        extra.any? ? entry.merge("files" => extra) : entry
      end
      key
    end

    def server_key(id, where)
      server = MCPServer.find_by(id: id) or return unresolved("#{where}: MCP server #{id} no longer exists")
      if server.internal?
        key = key_for("mcp_servers", server.id, server.name)
        @servers[server.id] ||= { "key" => key, "internal" => server.name }
        return key
      end
      return unresolved("#{where}: MCP server #{server.name} belongs to another project") unless server.scope == @project

      key = key_for("mcp_servers", server.id, server.name)
      @servers[server.id] ||= server.connector_name.present? ? connector_entry(server, key) : custom_server_entry(server, key)
      key
    end

    def connector_entry(server, key)
      target = server.connector_manifest.to_h["installed_target"].to_h
      # The snapshot carries the target as it was installed — with the package
      # release it was pinned to — so the template installs that exact release.
      manifest = server.connector_manifest.to_h.except("installed_target")
      manifest["targets"] = Array(manifest["targets"]).map { |t| t["id"] == target["id"] ? target : t }
      path = "snapshots/connectors/#{key}.json"
      @files[path] = "#{JSON.pretty_generate(manifest)}\n"
      values = templated_inputs(server, target)
      { "key" => key, "connector" => { "name" => server.connector_name, "version" => server.connector_version.to_s,
                                       "target" => target["id"].to_s,
                                       "manifest" => { "path" => path, "sha256" => sha(path) },
                                       "values" => values.presence }.compact }
    end

    # A connector's header/env values are keyed by the manifest's input keys,
    # so they export as `values` — provided each is a config item reference.
    def templated_inputs(server, target)
      Array(target["inputs"]).each_with_object({}) do |input, values|
        value = (input["kind"] == "env" ? server.env : server.headers).to_h[input["key"]]
        next if value.blank?

        if input["value_template"].present?
          unresolved("MCP server #{server.name}: input #{input['key']} is built from a template and cannot be exported; " \
                     "set it to a config_item: reference first")
        else
          values[input["key"]] = reference_or_error(server, input["key"], value)
        end
      end
    end

    def custom_server_entry(server, key)
      custom = { "name" => server.name, "description" => server.description, "transport" => server.transport.to_s,
                 "url" => server.url, "command" => server.command, "args" => server.args.presence,
                 "headers" => server.headers.to_h.to_h { |k, v| [ k, reference_or_error(server, k, v) ] }.presence,
                 "env" => server.env.to_h.to_h { |k, v| [ k, reference_or_error(server, k, v) ] }.presence,
                 "auth_type" => server.auth_type.to_s }.compact
      { "key" => key, "custom" => custom }
    end

    # Fail closed: a literal value might be a secret, and the exporter does not guess.
    def reference_or_error(server, name, value)
      value.to_s.scan(CONFIG_ITEM_REF).flatten.each { |ref| @config_item_names_used << ref }
      return value if value.to_s.match?(Validator::REFERENCE_VALUE)

      unresolved("MCP server #{server.name}: #{name} holds a literal value — store it as a config item and use " \
                 "config_item:NAME, then export again")
      nil
    end

    def tool_key(id, where)
      tool = Tool.find_by(id: id) or return unresolved("#{where}: tool #{id} no longer exists")
      key = key_for("tools", tool.id, tool.name)
      if tool.platform_tool?
        @tools[tool.id] ||= { "key" => key, "platform" => tool.name }
        return key
      end
      return unresolved("#{where}: tool #{tool.name} belongs to another project") unless tool.scope == @project

      @tools[tool.id] ||= custom_tool_entry(tool, key)
      key
    end

    def custom_tool_entry(tool, key)
      unless tool.docker_image.to_s.match?(/@sha256:\h{64}\z/)
        unresolved("tool #{tool.name}: its image #{tool.docker_image} is not pinned by digest (image@sha256:…)")
      end
      files = tool.tool_files.map do |file|
        if file.content.nil? && file.file_data.present?
          unresolved("tool #{tool.name}: binary file #{file.path} cannot be exported yet")
          next
        end
        from = "tools/#{key}/#{file.path.delete_prefix('/workspace/')}"
        @files[from] = file.content.to_s
        { "path" => file.path, "from" => from }
      end.compact
      { "key" => key, "name" => tool.name, "display_name" => tool.display_name, "description" => tool.description,
        "execution_mode" => "container", "docker_image" => tool.docker_image, "command" => tool.command,
        "input_schema" => tool.input_schema.presence, "required_config_items" => tool.required_config_items.presence,
        "requires_integration" => tool.requires_integration, "files" => files.presence }.compact
    end

    def asset_key(id, where)
      asset = Asset.find_by(id: id)
      return unresolved("#{where}: asset #{id} no longer exists") unless asset
      if asset.scope_type == "Company"
        @notes << "Company asset #{asset.name} is shared by the company and is not exported."
        return nil
      end
      return unresolved("#{where}: uses asset #{asset.name} — export with include_assets") unless @include_assets

      key = key_for("assets", asset.id, asset.name)
      @assets[asset.id] ||= begin
        version = asset.versions.order(:version).last
        path = "assets/#{key}/#{version&.file&.original_filename.presence || asset.name}"
        @files[path] = version&.file&.read.to_s
        { "key" => key, "name" => asset.name, "folder" => asset.folder.presence, "path" => path,
          "tags" => asset.tags.presence }.compact
      end
      key
    end

    def config_item_name(id, where)
      item = ConfigItem.find_by(id: id, scope: @project) or return unresolved("#{where}: config item #{id} is not in this project")
      @config_item_ids << item.id
      item.name
    end

    def repository_key(id)
      repository = @project.repositories.find_by(id: id) or return nil
      @repository_ids << repository.id
      key_for("repositories", repository.id, repository.full_name.split("/").last)
    end

    # ---- REST connectors and modules ---------------------------------------

    def collect_requested_rest_and_modules
      @api_connector_ids.each do |id|
        connector = ApiConnector.for_project(@project).find_by(id: id)
        connector ? register_connector(connector, "api connector #{connector.name}") : unresolved("api connector #{id} is not in this project")
      end
      @module_definition_ids.each do |id|
        definition = ModuleDefinition.for_project(@project).find_by(id: id)
        next unresolved("module definition #{id} is not in this project") unless definition

        collect_module(definition.kind, "#{definition.namespace}/#{definition.slug}@#{definition.version}", "module definition #{id}")
      end
    end

    # A step that came from a composite keeps its provenance; the composite travels too when it can, and is otherwise
    # only a note, because the expanded steps are ordinary steps.
    def collect_composite_ref(step, where)
      ref = step.composite.to_h["ref"]
      return unless ref.is_a?(String) && Modules::Manifest.split_ref(ref)

      namespace, slug, version = Modules::Manifest.split_ref(ref)
      if namespace == Modules::Registry::BUILTIN_NAMESPACE
        return @notes << "#{where} came from the built-in block #{ref}. Built-in blocks are part of Aixle and need no export; " \
                         "the step is exported as an ordinary step."
      end

      definition = ModuleDefinition.for_project(@project).find_by(kind: "block", namespace: namespace, slug: slug, version: version)
      if definition && exportable?(definition, "block #{ref}", where, record_error: false)
        collect_module("block", ref, where)
      else
        @notes << "#{where} came from the block #{ref}, which is not available to export; the step is exported as an ordinary step."
      end
    end

    # The block, type or capability a package ships (renamed into the export's namespace), or the ref unchanged for a built-in
    # module and for one an install of another package created, which the package then requires instead.
    def collect_module(kind, ref, where)
      return @ref_map[[ kind, ref ]] if @ref_map.key?([ kind, ref ])

      namespace, slug, version = Modules::Manifest.split_ref(ref)
      return ref if namespace.nil? || namespace == BUILTIN_NAMESPACE

      definition = ModuleDefinition.for_project(@project).find_by(kind: kind, namespace: namespace, slug: slug, version: version)
      return unresolved("#{where}: #{kind} #{ref} is not in this project") unless definition
      return unless exportable?(definition, "#{kind} #{ref}", where)

      if definition.template_install
        require_dependency(definition.template_install, "#{kind} #{ref}", where)
        return @ref_map[[ kind, ref ]] = ref
      end

      renamed = "#{@namespace}/#{slug}@#{version}"
      @notes << "#{kind.capitalize} #{ref} is exported as #{renamed}." if renamed != ref
      @ref_map[[ kind, ref ]] = renamed
      @modules[definition.id] = ModuleEntry.new(definition, renamed)
      Packages::ModuleRefs.refs(definition.manifest).each { |ref_kind, named| collect_module(ref_kind, named, "#{kind} #{ref}") }
      collect_connection(definition, "#{kind} #{ref}") if kind == "block"
      renamed
    end

    def collect_connection(definition, where)
      uses = definition.manifest["uses"].to_h
      return if uses["connection"].blank?

      case uses["transport"]
      when "rest" then collect_block_operation(definition, uses, where)
      when "mcp" then collect_block_server(definition, uses, where)
      else unresolved("#{where}: it uses transport #{uses['transport'].inspect}, which a package can't carry")
      end
    end

    def collect_block_operation(definition, uses, where)
      connector = definition.bound_connection if definition.bound_connection_type == "ApiConnector"
      connector ||= ApiConnector.for_project(@project).find_by(name: uses["connection"])
      return unresolved("#{where}: its connector #{uses['connection']} is not in this project") unless connector && connector.scope == @project

      operation = connector.api_operations.find_by(name: uses["operation"])
      return unresolved("#{where}: connector #{connector.name} has no operation #{uses['operation']}") unless operation

      register_operation(operation, where)
    end

    def collect_block_server(definition, uses, where)
      server = definition.bound_connection if definition.bound_connection_type == "MCPServer"
      server ||= MCPServer.for_project(@project).unarchived.find_by(name: uses["connection"])
      return unresolved("#{where}: its MCP server #{uses['connection']} is not in this project") unless server

      server_key(server.id, where)
      entry = @servers[server.id]
      named = entry && (entry.dig("custom", "name") || entry.dig("connector", "name") || entry["internal"])
      unresolved("#{where}: MCP server #{server.name} is exported as #{named}, so the block's connection name would not match") if named && named != uses["connection"]
    end

    # The package key (or a dependency's key) and operation name an action step or composite node calls.
    def rest_target(operation_id, where)
      operation = ApiOperation.joins(:api_connector).merge(ApiConnector.for_project(@project)).find_by(id: operation_id)
      return unresolved("#{where}: REST operation #{operation_id} is not in this project") unless operation

      register_operation(operation, where)
    end

    # Adds the operation's connector to the export (or to the dependencies) and returns how a step names it.
    def register_operation(operation, where)
      connector = operation.api_connector
      return unless exportable?(operation, "operation #{connector.name} #{operation.name}", where)

      entry = register_connector(connector, where)
      if connector.template_install
        return unresolved("#{where}: connector #{connector.name} was installed without a package key") if connector.package_key.blank?

        return { "api_connector" => connector.package_key, "api_operation" => operation.name, "package" => connector.template_install.identifier }
      end
      return unless entry

      entry.used_operation_ids << operation.id
      { "api_connector" => entry.key, "api_operation" => operation.name }
    end

    # The entry that exports the connector, or nil when an install of another package owns it (the package is required
    # instead) or it cannot be exported.
    def register_connector(connector, where)
      return unless exportable?(connector, "connector #{connector.name}", where)
      if connector.template_install
        require_dependency(connector.template_install, "connector #{connector.name}", where)
        return
      end

      @connectors[connector.id] ||= ConnectorEntry.new(connector, key_for("api_connectors", connector.id, connector.name), Set.new)
    end

    def exportable?(record, label, where, record_error: true)
      reason = if record.rejected? then "was rejected"
      elsif record.package_revoked? then "was revoked by its publisher"
      elsif !record.reviewed? then "is waiting for review; approve it before exporting"
      elsif !record.enabled? then "is disabled; enable it before exporting"
      end
      return true unless reason

      unresolved("#{where}: #{label} #{reason}") if record_error
      false
    end

    def require_dependency(install, label, where)
      return @dependencies[install.id] = install unless install.uninstalled_at

      unresolved("#{where}: #{label} came from #{install.identifier}, which was uninstalled")
    end

    def export_api_connectors
      @connectors.values.sort_by(&:key).map { |entry| connector_definition(entry) }
    end

    def connector_definition(entry)
      connector = entry.record
      Packages::ConnectorRules.secret_names(connector.auth_type, connector.auth_config).each do |name|
        @connector_secret_names << name
      end
      operations = connector.api_operations.order(:name).to_a
      kept = operations.select { |operation| entry.used_operation_ids.include?(operation.id) || exportable?(operation, "", "", record_error: false) }
      (operations - kept).each { |operation| @notes << "Operation #{connector.name} #{operation.name} is not available to export and was left out." }
      definition = { "key" => entry.key, "name" => connector.name, "description" => connector.description.presence,
                     "base_url" => connector.base_url, "auth_type" => connector.auth_type, "auth_config" => connector.auth_config.to_h,
                     "default_headers" => connector.default_headers.to_h.presence, "rate_limit" => connector.rate_limit.presence,
                     "operations" => kept.map { |operation| operation_definition(operation) } }.compact
      found = Packages::CredentialScan.find(definition, "api connector #{connector.name}")
      unresolved("#{found} looks like a credential; a package names secrets, it never carries them") if found
      definition
    end

    def operation_definition(operation)
      { "name" => operation.name, "http_method" => operation.http_method, "path" => operation.path,
        "summary" => operation.summary.presence, "description" => operation.description.presence, "effect" => operation.effect,
        "input_schema" => operation.input_schema, "cost_cents" => operation.cost_cents, "unit_cost_cents" => operation.unit_cost_cents,
        "quantity_path" => operation.quantity_path, "async" => operation.async_config,
        "pagination" => operation.pagination_config, "response_files" => operation.response_files }.compact
    end

    # Each module is one file, so the package digest covers it byte for byte (C2).
    def export_modules
      @modules.values.group_by(&:ref).each do |ref, entries|
        unresolved("#{entries.map { |entry| entry.definition.manifest.values_at('namespace', 'slug').join('/') }.join(' and ')} would both become #{ref}") if entries.size > 1
      end
      @modules.values.sort_by(&:ref).filter_map do |entry|
        data = module_data(entry)
        path = "modules/#{entry.definition.kind}/#{entry.definition.slug}@#{entry.definition.version}.json"
        @files[path] = "#{JSON.pretty_generate(data)}\n"
        { "kind" => entry.definition.kind, "ref" => entry.ref, "path" => path, "sha256" => sha(path) }
      end
    end

    def module_data(entry)
      where = "#{entry.definition.kind} #{entry.ref}"
      data = entry.definition.manifest.deep_dup
      data["graph"] = { "steps" => composite_steps(data.dig("graph", "steps"), where) } if data["executor"] == "composite"
      data = Packages::ModuleRefs.rewrite(data) { |kind, ref| @ref_map[[ kind, ref ]] }
      data.merge("namespace" => @namespace)
    end

    def composite_steps(steps, where)
      Array(steps).map do |step|
        step_where = "#{where} step #{step['key']}"
        if step["repository_ids"].present?
          unresolved("#{step_where}: repositories can't be named by a block in a package")
          next step
        end
        Actions::FileLinks.package_errors(step.to_h.dig("kind_config", "arguments")).each { |message| unresolved("#{step_where}: #{message}") }
        namer = ResourceNamer.new(->(id) { agent_key(id, step_where) }, ->(kind, id) { composite_row_key(kind, id, step_where) },
                                  ->(id) { rest_target(id, step_where) })
        Modules::Composite::PackageKeys.to_keys([ step ], namer).first
      end
    end

    def composite_row_key(kind, id, where)
      case kind
      when :tools then tool_key(id, where)
      when :skills then skill_key(id, where)
      when :mcp_servers then server_key(id, where)
      when :assets then asset_key(id, where)
      when :config_items then config_item_name(id, where)
      end
    end

    def dependency_requirements
      @dependencies.values.sort_by(&:id).map do |install|
        { "ref" => "#{install.identifier}@#{install.version}", "digest" => install.package_digest,
          "source" => ("company" if install.package_version&.company_id) }.compact
      end
    end

    # ---- board, triggers, config, requirements ----------------------------

    def export_board
      board = @project.board
      { "name" => board.name,
        "columns" => board.board_columns.map do |column|
          { "key" => key_for("columns", column.id, column.name), "name" => column.name, "purpose" => column.purpose.presence }.compact
        end }
    end

    def export_triggers
      workflow_ids = @keys["workflows"].keys
      column_triggers = ColumnWorkflowBinding.joins(board_column: :board)
                                             .where(boards: { project_id: @project.id }, workflow_id: workflow_ids)
      bindings = TriggerBinding.where(project: @project, workflow_id: workflow_ids).order(:id)
      triggers = []
      if @include_board
        triggers += column_triggers.map do |binding|
          { "kind" => "column", "workflow" => @keys["workflows"][binding.workflow_id],
            "column" => @keys["columns"][binding.board_column_id], "trigger_mode" => binding.trigger_mode.to_s,
            "cooldown_seconds" => binding.cooldown_seconds }
        end
      elsif column_triggers.any?
        @notes << "Column triggers are left out because the board is not exported."
      end
      triggers + bindings.map { |binding| binding_entry(binding) }
    end

    def binding_entry(binding)
      kind = WorkflowTriggers::Serializer.kind(binding.event_type)
      filter = binding.filter_predicate.to_h
      filter = chat_conditions(binding, filter) if kind == "chat"
      entry = { "kind" => kind, "workflow" => @keys["workflows"][binding.workflow_id], "name" => binding.name,
                "trigger_mode" => binding.trigger_mode.to_s, "subject_policy" => binding.subject_policy.to_s,
                "subject_title_template" => binding.subject_title_template,
                "filter_predicate" => filter.presence, "cooldown_seconds" => binding.cooldown_seconds,
                "status_reporting" => binding.status_reporting.to_s }
      entry["chat_provider"] = binding.chat_provider if kind == "chat"
      entry["event_type"] = binding.event_type if %w[event tracker pull_request].include?(kind) || binding.chat_action?
      entry.merge!("clickable_by" => binding.clickable_by.to_s, "lock_buttons" => binding.lock_buttons) if binding.chat_action?
      # A tracker or repository is this project's, so the exported trigger listens
      # to any of the installing project's; status names differ between trackers.
      entry["aixle_changes"] = binding.aixle_changes.to_s if %w[tracker pull_request].include?(kind)
      entry["copy_attachments"] = true if kind == "tracker" && binding.copy_attachments
      if kind == "tracker" && binding.project_tracker_id
        @notes << "Tracker trigger #{binding.name || binding.id}: exported for any tracker of the installing project."
      end
      if kind == "pull_request" && binding.repository_id
        @notes << "Pull request trigger #{binding.name || binding.id}: exported for any repository of the installing project."
      end
      entry["cron"] = binding.schedule_config["cron"] if kind == "schedule"
      entry["timezone"] = binding.schedule_config["timezone"].presence if kind == "schedule"
      entry["subject_column"] = @keys["columns"][binding.subject_column_id] if binding.subject_column_id && @include_board
      if kind == "email"
        # A sender list names this team's people, so an installer starts from its own members.
        policy = binding.email_inbox&.sender_policy.to_s
        entry["sender_policy"] = policy == "list" ? "members" : policy.presence
        @notes << "Email trigger #{binding.name || binding.id}: its address and sender list are not exported; the installer gets a new address."
      end
      if kind == "webhook"
        endpoint = WebhookEndpoint.where(project: @project).find { |e| e.config["event_type"] == binding.event_type }
        entry["verification_strategy"] = endpoint&.verification_strategy.to_s.presence
        @notes << "Webhook trigger #{binding.name || binding.id}: its URL and secret are not exported; the installer gets a new endpoint."
      end
      entry.compact
    end

    # A channel is connected to one company, so the installer connects its own.
    def chat_conditions(binding, filter)
      if binding.chat_conversation_id || filter.key?("channel")
        @notes << "Chat trigger #{binding.name || binding.id}: its channel is not exported; the installer connects one."
      end
      filter.except("provider").reject { |key, _| TriggerBinding.chat_routing_key?(key) }
    end

    def export_config_items
      items = ConfigItem.where(id: @config_item_ids.to_a).or(ConfigItem.for_project(@project).where(name: @config_item_names_used.to_a))
      items += Tool.where(id: @tools.keys).flat_map { |tool| ConfigItem.for_project(@project).where(name: Array(tool.required_config_items)).to_a }
      items = items.uniq(&:id).sort_by(&:name)
      variables = items.select { |item| item.variable? && @connector_secret_names.exclude?(item.name) }.map do |item|
        @notes << "Variable #{item.name} is exported with its value — turn it into an {{inputs.*}} placeholder if it is specific to this project."
        { "name" => item.name, "value" => item.value.to_s, "description" => item.description.presence }.compact
      end
      secrets = items.select { |item| item.secret? || @connector_secret_names.include?(item.name) }.map { |item| { "name" => item.name, "description" => item.description.presence }.compact }
      # Referenced but not in the project yet — the state a template install leaves
      # until the user adds the value. Declared as a secret: the safe assumption.
      referenced = @config_item_names_used.to_a + @connector_secret_names.to_a +
                   Tool.where(id: @tools.keys).flat_map { |tool| Array(tool.required_config_items) }
      (referenced.uniq - items.map(&:name)).sort.each do |name|
        @notes << "#{name} is referenced but has no value in this project; it is exported as a secret the installer asks for."
        secrets << { "name" => name }
      end
      [ variables, secrets ]
    end

    # The providers of the integrations the workflows and steps attach, read through the project's
    # tenant: an id the project does not own names no provider.
    def attached_integration_providers
      TenantScope.owned(Integration, project: @project, company: @project.company)
                 .where(id: @attached_integration_ids.to_a).pluck(:provider).map(&:to_s)
    end

    def export_requires(secrets, triggers)
      integrations = Tool.where(id: @tools.keys).filter_map(&:requires_integration)
      integrations += triggers.filter_map { |trigger| trigger["chat_provider"] }
      integrations += Repository.where(id: @repository_ids.to_a).filter_map { |r| r.integration&.provider&.to_s }
      integrations += attached_integration_providers
      repositories = Repository.where(id: @repository_ids.to_a).map do |repository|
        key = @keys["repositories"][repository.id]
        @notes << "Repository #{key} is named after #{repository.full_name} and keeps this project's purpose text — " \
                  "rename the key and rewrite the purpose to describe the role the installer's repository plays."
        { "key" => key, "purpose" => repository.purpose.presence }.compact
      end
      requires = { "integrations" => integrations.uniq.presence, "repositories" => repositories.presence,
                   "secrets" => secrets.presence, "packages" => dependency_requirements.presence }.compact
      @notes << "Write README.md#{' and SETUP.md' if requires.any?} next to template.yaml — " \
                "the catalog validator refuses the package without #{requires.any? ? 'them' : 'it'}."
      requires
    end

    # ---- helpers ----------------------------------------------------------

    def key_for(section, id, name)
      @keys[section][id] ||= begin
        base = name.to_s.downcase.gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "")
        base = "x_#{base}" unless base.match?(/\A[a-z]/)
        base = base.first(60)
        taken = @keys[section].values
        candidate = base
        n = 1
        candidate = "#{base}_#{n += 1}" while taken.include?(candidate)
        candidate
      end
    end

    def sha(path) = Digest::SHA256.hexdigest(@files[path])

    def unresolved(message)
      @errors << message
      nil
    end
  end
end
