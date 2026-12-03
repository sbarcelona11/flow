# frozen_string_literal: true

class WorkflowDuplicator
  SOURCE_OWNERS = { Asset => :assets, MCPServer => :mcp_servers, Tool => :tools, Skill => :skills,
                    ConfigItem => :config_items }.freeze

  # #duplicate! returns the new Workflow (backwards-compatible). A summary of the
  # resources that were NOT copied / need manual setup is exposed afterwards via
  # #summary so the controller can surface a "needs setup" notice (see #302).
  # A server copied into another project is a new row that points somewhere and carries secret references, so the copy
  # needs a door: `reviewer:` (a web controller's token) stamps it approved, `proposal:` (a tool) leaves it waiting for
  # review. Only a cross-project copy of a server asks for one.
  def initialize(source_workflow, target_scope:, name: nil, actor: Versions::Actor.system, reviewer: nil, proposal: nil)
    @source = source_workflow
    @target_scope = target_scope
    @name = name
    @actor = actor
    @reviewer = reviewer
    @proposal = proposal
  end

  attr_reader :summary

  def duplicate!
    @summary = nil
    @instances = {}

    workflow = ActiveRecord::Base.transaction do
      @dep_copier = DependencyCopier.new(source: @source, target_project: target_project, actor: @actor,
                                            reviewer: @reviewer, proposal: @proposal)

      new_workflow = @target_scope.workflows.new(
        name: available_name,
        description: @source.description,
        budget_cents: @source.budget_cents,
        config: remapped_config(@source.linked_config)
      )

      Versions.save!(new_workflow, actor: @actor, metadata: { "duplicated_from" => @source.id }) do
        new_workflow.save!
        copy_steps(new_workflow)
      end

      new_workflow
    end

    @summary = @dep_copier.summary if @dep_copier && target_project
    workflow
  end

  private

  def copy_steps(new_workflow)
    step_id_map = {}
    step_pairs = []

    @source.steps.not_deleted.includes(:resource_links).order(:position).each do |step|
      new_step = duplicate_step(step, new_workflow)
      step_id_map[step.id] = new_step.id
      step_pairs << [ step, new_step ]
    end

    step_pairs.each do |source_step, new_step|
      attrs = {}
      if source_step.depends_on_step_ids.present?
        attrs[:depends_on_step_ids] = source_step.depends_on_step_ids.filter_map { |old_id| step_id_map[old_id] }
      end
      if source_step.branch_dependencies.present?
        attrs[:branch_dependencies] = source_step.branch_dependencies.filter_map { |old_id, branch| [ step_id_map[old_id.to_i].to_s, branch ] if step_id_map.key?(old_id.to_i) }.to_h.presence
      end
      if !source_step.port_bindings.nil? && new_step.composite
        kept = Modules::PortBindings.prune(source_step.port_bindings) { |ref| step_id_map.key?(ref.to_i) }
        attrs[:port_bindings] = Modules::PortBindings.remap(kept) { |ref| step_id_map.fetch(ref.to_i) }
      end
      dropped = dropped_ports(source_step)
      text = ported(source_step, source_step.instructions, dropped, whole: false, agent: true)
      attrs[:instructions] = carried_instructions(text, step_id_map) if text
      carried = carried_arguments(ported_arguments(new_step.kind_config, source_step, dropped), step_id_map) if new_step.action?
      carried = carried_run_workflow_inputs(new_step.kind_config, step_id_map) if new_step.kind_run_workflow?
      attrs[:kind_config] = carried if carried && carried != new_step.kind_config
      new_step.update!(attrs) if attrs.any?
    end
  end

  # A map is carried only with the block instance it belongs to. A step copied without it (a block the other project
  # lacks) gets its ports written into the text instead, so the copy runs as the source did.
  def dropped_ports(step)
    step.port_bindings if step.port_bindings.is_a?(Hash) && !carried_composite(step)
  end

  # Within the source project the stored composite stays. Into another project it follows with a fresh instance per
  # source instance, when the block is built-in or a definition with that ref is usable there; otherwise it is dropped.
  def carried_composite(step)
    composite = step.composite
    return composite if composite.nil? || duplicating_within_source_project?
    return unless target_project && block_usable?(composite["ref"])

    @instances ||= {}
    composite.merge("instance" => @instances[composite["instance"]] ||= SecureRandom.uuid)
  end

  def block_usable?(ref)
    return Modules::BuiltinBlocks.find(ref).present? if Modules::Manifest.split_ref(ref)&.first == Modules::Registry::BUILTIN_NAMESPACE

    @target_registry ||= Modules::Registry.new(target_project)
    @target_registry.block(ref).status == "valid"
  rescue Modules::Registry::Unknown
    false
  end

  def ported(step, text, dropped, whole:, agent:)
    Modules::PortBindings.materialize_dropped(text, dropped, whole: whole, agent: agent)
  rescue Modules::PortBindings::Unmaterializable => e
    step.errors.add(:port_bindings, "#{step.name}: #{e.message}")
    raise ActiveRecord::RecordInvalid, step
  end

  def ported_arguments(config, step, dropped)
    return config if dropped.blank? || !config["arguments"].is_a?(Hash)

    config.merge("arguments" => Actions::OutputInputs.map_strings(config["arguments"]) do |text|
      ported(step, text, dropped, whole: text.match?(Modules::Composite::WHOLE_PORT), agent: false)
    end)
  end

  # References follow the copy the way the id columns do: steps through the new
  # ids, servers, tools, skills and config items through DependencyCopier (config
  # items by name), assets by the carry rule. One that cannot follow becomes its
  # name in plain text — never an id that still points into the source project.
  def carried_instructions(text, step_id_map)
    InstructionReferences.rewrite(text) do |ref|
      next nil unless ref.valid?

      case ref.type
      when "step"
        (id = step_id_map[ref.id.to_i]) ? "{{step:#{id}}}" : source_name(Step, ref.id)
      when "output"
        (id = step_id_map[ref.id.to_i]) ? "{{output:#{id}:#{ref.name}}}" : ref.name
      when "mcp"
        (id = @dep_copier.map_mcp_server_ids([ ref.id ]).first) ? "{{mcp:#{id}}}" : source_name(MCPServer, ref.id)
      when "asset"
        carried_asset_ids([ ref.id ]).any? ? nil : source_name(Asset, ref.id)
      when "tool"
        (id = @dep_copier.map_tool_ids([ ref.id ]).first) ? "{{tool:#{id}}}" : source_name(Tool, ref.id)
      when "skill"
        (id = @dep_copier.map_skill_ids([ ref.id ]).first) ? "{{skill:#{id}}}" : source_name(Skill, ref.id)
      when "config_item"
        (id = @dep_copier.map_config_item_ids([ ref.id ]).first) ? "{{config_item:#{id}}}" : source_name(ConfigItem, ref.id)
      end
    end
  end

  # An action's `{{output:…}}` arguments follow the copied steps. One naming a step that was not copied is left as it
  # is, so the copy's save refuses it as unknown instead of reading a step of the source workflow.
  def carried_arguments(config, step_id_map)
    arguments = Actions::OutputInputs.map_strings(config["arguments"]) do |text|
      InstructionReferences.rewrite(text) do |ref|
        id = ref.type == "output" && ref.valid? && step_id_map[ref.id.to_i]
        "{{output:#{id}:#{ref.name}}}" if id
      end
    end
    config.merge("arguments" => arguments)
  end

  def source_name(model, id)
    scope = if model == Step
              @source.steps
    elsif @source.scope_type == "Project"
              ProjectOwnedReferences::OWNERS.fetch(SOURCE_OWNERS.fetch(model)).call(@source.scope)
    end
    scope&.find_by(id: id)&.name || model.model_name.human.downcase
  end

  # nil unless we're copying into a Project (in-company duplicate / catalog copy).
  # When nil (e.g. duplicating to a Company scope for publish/seed), every map_*
  # is an identity function, preserving the pre-#302 behavior exactly.
  def target_project
    @target_scope if @target_scope.is_a?(Project)
  end

  def remapped_config(config)
    config["base_aws_oidc_role_ids"] = @dep_copier.map_aws_oidc_role_ids(config["base_aws_oidc_role_ids"])
    config["base_integration_ids"] = @dep_copier.map_integration_ids(config["base_integration_ids"])
    return config unless target_project

    config["base_tool_ids"]       = @dep_copier.map_tool_ids(config["base_tool_ids"])             if config["base_tool_ids"]
    config["base_skill_ids"]      = @dep_copier.map_skill_ids(config["base_skill_ids"])           if config["base_skill_ids"]
    config["base_mcp_server_ids"] = @dep_copier.map_mcp_server_ids(config["base_mcp_server_ids"]) if config["base_mcp_server_ids"]
    config["base_repository_ids"] = carried_repository_ids(config["base_repository_ids"])         if config["base_repository_ids"]
    if config["base_config_item_ids"]
      config["base_config_item_ids"] = @dep_copier.map_config_item_ids(config["base_config_item_ids"])
    end
    config["base_asset_ids"]      = carried_asset_ids(config["base_asset_ids"])                   if config["base_asset_ids"]
    config
  end

  # Repositories are project-scoped and there is nothing to remap them onto: the
  # target project has its own repositories, or none. Carrying the ids across would
  # point the copy at another project's code, so anything but a same-project
  # duplicate starts with an empty selection.
  def carried_repository_ids(ids)
    return [] if ids.blank?

    duplicating_within_source_project? ? ids : []
  end

  # Assets are not copied (D5). Company assets are shared, so they carry over;
  # another project's assets cannot be reached from the copy and are dropped.
  def carried_asset_ids(ids)
    return ids if ids.blank? || target_project.nil?

    foreign = ProjectOwnedReferences.foreign_ids(target_project, :assets, ids)
    ids.reject { |id| foreign.include?(id.to_i) }
  end

  # An action's target follows the copy like the step's id lists do. One that
  # cannot follow keeps its id, which the step then refuses as unavailable.
  def carried_kind_config(step)
    config = step.kind_config
    return carried_approval_config(step) if step.kind_approval?
    return carried_run_workflow_config(step) if step.kind_run_workflow?
    return config unless step.action?

    # A block names a module of the source project; another project may not have it.
    config = config.except("block") unless duplicating_within_source_project?

    case config["target"]
    when "mcp_tool"
      config.merge("mcp_server_id" => @dep_copier.map_mcp_server_ids([ config["mcp_server_id"] ]).first || config["mcp_server_id"])
    when "wrapper"
      config.merge("tool_id" => @dep_copier.map_tool_ids([ config["tool_id"] ]).first || config["tool_id"])
    when "http_request"
      carried_http_request(config)
    else
      config
    end
  end

  # A body is an id of the source project's workflows, so another project's copy keeps its inputs, collected outputs and cap
  # and is asked to choose the workflow again. The collected outputs stay so what reads them downstream still resolves; a body
  # chosen later is checked against its own step ids, which a step id of the source project can't match.
  def carried_run_workflow_config(step)
    config = step.kind_config
    return config if duplicating_within_source_project?

    @dep_copier.report_run_workflow(step.name)
    config.except("workflow_id")
  end

  # The bindings that read a step follow the copied steps; one naming a step that was not copied is left as it is, so the
  # copy's save refuses it as unknown instead of reading a step of the source workflow.
  def carried_run_workflow_inputs(config, step_id_map)
    Workflows::ForEach.remap(config) { |ref| step_id_map[ref.to_i] || ref }
  end

  # Reviewers are people of the source project, so they stay behind with a note; notify is a plain setting and stays.
  def carried_approval_config(step)
    config = step.kind_config
    return config if duplicating_within_source_project?

    @dep_copier.report_reviewers(step.name) if config["reviewers"].present?
    Approvals::Deciders.portable(config, keep_notify: true)
  end

  # A secret goes only to an allow-listed host: the copy keeps it when the new project has a secret of that name and
  # allows the host, and sends the request without one otherwise.
  def carried_http_request(config)
    return config if config["secret_id"].nil? || duplicating_within_source_project?

    mapped = @dep_copier.map_config_item_ids([ config["secret_id"] ]).first
    host = Egress::RequestCheck.declared_host(config.dig("arguments", "url"))
    usable = target_project && mapped && Egress::RequestCheck.secret_item(target_project, mapped) &&
             Egress::AllowedHosts.allowed?(target_project, host)
    return config.merge("secret_id" => mapped) if usable

    @dep_copier.report_config_item(ConfigItem.find_by(id: config["secret_id"])&.name) if mapped
    config.except("secret_id")
  end

  def duplicating_within_source_project?
    target_project.present? && @source.scope_type == "Project" && @source.scope_id == target_project.id
  end

  def available_name
    base = @name.presence || @source.name
    # sanitize_sql_like escapes %, _ and \ in the user-controlled name so a
    # workflow named e.g. "a%" can't turn the prefix probe into a wildcard match.
    existing = @target_scope.workflows.active.where("workflows.name LIKE ?", "#{Workflow.sanitize_sql_like(base)}%").pluck(:name)
    return base unless existing.include?(base)

    counter = 1
    counter += 1 while existing.include?("#{base} (#{counter})")
    "#{base} (#{counter})"
  end

  def duplicate_step(step, workflow)
    new_step = workflow.steps.create!(
      name: step.name,
      # Written once every step has its new id (#copy_steps): a reference may name
      # a step later in the list, and an id from the source project would not pass
      # the copy's ownership check.
      instructions: nil,
      position: step.position,
      agent_id: @dep_copier.map_agent_id(step.agent_id),
      allow_non_interactive: step.allow_non_interactive,
      kind: step.kind,
      kind_config: carried_kind_config(step),
      inherited_kind_config: (step.kind_config if duplicating_within_source_project?),
      canvas_position: step.canvas_position,
      composite: carried_composite(step),
      port_bindings: nil,
      budget_cents: step.budget_cents,
      skip_policy: step.skip_policy,
      on_failure: step.on_failure,
      max_retries: step.max_retries,
      preferred_model: step.preferred_model,
      reasoning_effort: step.reasoning_effort,
      bmad_enabled: step.bmad_enabled,
      required_agent_runtime: step.required_agent_runtime,
      input_asset_specs: step.input_asset_specs,
      output_asset_specs: step.output_asset_specs,
      tool_ids: @dep_copier.map_tool_ids(step.tool_ids),
      mcp_server_ids: @dep_copier.map_mcp_server_ids(step.mcp_server_ids),
      skill_ids: @dep_copier.map_skill_ids(step.skill_ids),
      asset_ids: carried_asset_ids(step.asset_ids),
      repository_ids: carried_repository_ids(step.repository_ids),
      # Resolved by name in the target project; ids are never carried across a
      # secrets boundary. Anything missing is reported by DependencyCopier#summary.
      config_item_ids: @dep_copier.map_config_item_ids(step.config_item_ids),
      aws_oidc_role_ids: @dep_copier.map_aws_oidc_role_ids(step.aws_oidc_role_ids),
      integration_ids: @dep_copier.map_integration_ids(step.integration_ids),
      depends_on_step_ids: []
    )

    dropped = dropped_ports(step)
    step.sub_steps.active.each do |ss|
      new_step.sub_steps.create!(
        name: ss.name,
        instructions: ported(step, ss.instructions, dropped, whole: false, agent: true),
        position: ss.position,
        required: ss.required
      )
    end

    new_step
  end
end
