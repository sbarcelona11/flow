# frozen_string_literal: true

module Templates
  # Installs a catalog template (design §7.3). Everything is created in one
  # transaction from the mirrored package alone — nothing is fetched (D17) — and
  # the only network step, the OAuth probe of the created MCP servers, runs after
  # commit in Templates::ProbeServersJob, inline in the person's request (it needs
  # their reviewer token). A tool's install proposes its servers and probes nothing.
  #
  #   plan = Templates::Installer.new(...).plan     # what the page shows
  #   result = Templates::Installer.new(..., confirmed_digest: plan.digest).apply
  #
  # `apply` re-plans inside the transaction; if the plan moved since the user
  # confirmed it (a same-named agent appeared, the mirror synced a new version)
  # it raises PlanChanged instead of installing something nobody reviewed.
  #
  # A package with REST connectors or modules installs its dependencies first, one
  # TemplateInstall per version, and proposes every connector, operation and module
  # it brings (Packages::InstallRecords). Nothing here approves them: the web page's
  # "Install and enable" passes `apply` a block that does, which runs inside the
  # install's transaction, so a refused approval leaves nothing installed (C11).
  class Installer
    PlanChanged = Class.new(Planner::Error)
    UnresolvedConflicts = Class.new(Planner::Error)
    SecretWritten = Class.new(Planner::Error)

    # installs: one per package version installed, the dependencies first. created_records: every connector, operation and
    # module proposed, connectors first, then operations, then modules (the order they can be approved in).
    Result = Struct.new(:install, :project, :plan, :created, :server_ids, :installs, :created_records, keyword_init: true)

    RECORD_ORDER = %w[ApiConnector ApiOperation ModuleDefinition].freeze

    STEP_SETTINGS = %w[on_failure skip_policy max_retries preferred_model reasoning_effort required_agent_runtime
                       allow_non_interactive bmad_enabled input_asset_specs output_asset_specs kind kind_config
                       canvas_position budget_cents].freeze

    # @param secrets [Hash{String => String}] secret values typed on the install page
    # @param idempotency_key [String] one per install attempt: a double click or a
    #   retried MCP call returns the first install instead of creating a second
    # @param package_version [PackageVersion] install this recorded version instead of a catalog head
    # @param secret_bindings [Hash] connector secret name => {"value" => ...} | {"config_item_id" => id} (C10)
    # @param enable_servers [Boolean] with `reviewer:`, create the MCP servers approved by that person ("Install and
    #   enable" on a confirmed digest); otherwise they wait for review, tied to the install
    def initialize(user:, target:, idempotency_key:, catalog_template: nil, package_version: nil, inputs: {}, secrets: {},
                   resolutions: {}, expected: nil, confirmed_digest: nil, actor: nil, reviewer: nil, proposal: nil,
                   secret_bindings: {}, enable_servers: false)
      @catalog_template = catalog_template
      @package_version = package_version
      @source = catalog_template || package_version
      @secret_bindings = secret_bindings.to_h.to_h { |name, binding| [ name.to_s, binding.to_h.stringify_keys ] }
      @user = user
      @actor = actor || Versions::Actor.ui(user)
      @target = target
      @inputs = inputs
      @secrets = secrets.to_h.transform_keys(&:to_s).compact_blank
      @resolutions = resolutions
      @expected = expected
      @confirmed_digest = confirmed_digest
      @idempotency_key = idempotency_key.to_s
      @reviewer = reviewer
      @proposal = proposal
      @enable_servers = enable_servers
    end

    attr_reader :idempotency_key

    # Approvals of a v2 package that named a reviewer role instead of people. Filled by a fresh `apply` and emptied when
    # it rolls back; an idempotent replay (`Result#created` false) installs nothing and leaves it empty, so read it only
    # after an `apply` that created the install.
    def reviewer_placeholders = (@reviewer_placeholders ||= [])

    def plan(require_inputs: true, lock: false)
      Planner.new(catalog_template: @catalog_template, package_version: @package_version, user: @user, target: @target,
                  inputs: @inputs, resolutions: @resolutions, expected: @expected, provided_secrets: @secrets.keys,
                  require_inputs: require_inputs, secret_bindings: @secret_bindings, lock: lock).call
    end

    def apply
      raise ArgumentError, "idempotency_key is required" if @idempotency_key.blank?

      previous = TemplateInstall.find_by(installed_by: @user, idempotency_key: @idempotency_key)
      return Result.new(install: previous, project: previous.project, created: false) if previous

      reviewer_placeholders.clear
      result = ActiveRecord::Base.transaction { install!(plan(lock: true)).tap { |installed| yield installed if block_given? } }
      probe_servers(result)
      result
    rescue ActiveRecord::RecordNotUnique
      reviewer_placeholders.clear
      previous = TemplateInstall.find_by!(installed_by: @user, idempotency_key: @idempotency_key)
      Result.new(install: previous, project: previous.project, created: false)
    rescue StandardError
      reviewer_placeholders.clear
      raise
    end

    private

    # The validator checks a package's shape by format_version; the installer reads the canvas keys of a v2 package only.
    def canvas_package? = @package.format_version == 2

    def probe_servers(result)
      return if result.server_ids.blank? || @proposal

      ProbeServersJob.perform_now(result.install.id, result.server_ids, reviewer: @reviewer)
    end

    def install!(plan)
      raise Planner::NotInstallable, "This package can't be installed: #{plan.errors.join('; ')}" if plan.errors.any?
      raise UnresolvedConflicts, "Resolve every conflict before installing" unless plan.resolved?
      raise PlanChanged, "What this install would do changed since you reviewed it — review it again" if @confirmed_digest && @confirmed_digest != plan.digest
      if @proposal && plan.secret_bindings.each_value.any? { |binding| binding.kind == "config_item" }
        raise Planner::NotAllowed, "Only a person on the install page can send an existing secret to a package's host"
      end

      @plan = plan
      @package = plan.package
      @ids = Hash.new { |h, k| h[k] = {} }
      @project = plan.project || create_project!
      @builder = ProjectResources::Builder.new(@project, actor: @actor)

      install = @project.template_installs.create!(
        installed_by: @user, namespace: @source.namespace, slug: @source.slug, version: @source.version,
        commit_sha: @source.commit_sha, package_digest: @source.package_digest, package_version: plan.root_version || source_version,
        idempotency_key: @idempotency_key
      )
      @install = install

      create_config_items
      create_connector_secrets
      create_board
      create_assets
      create_agents
      create_skills
      create_tools
      create_mcp_servers
      installs, records = install_packages(install)
      create_workflows
      triggers = create_triggers
      create_setup_items(install, triggers)
      @catalog_template&.increment!(:install_count)
      audit_package_installs(installs, records)

      Result.new(install: install, project: @project, plan: plan, created: true, server_ids: created_server_ids,
                 installs: installs, created_records: records)
    rescue Packages::InstallRecords::Refused => e
      raise Planner::NotInstallable, "This package can't be installed: #{e.message}"
    end

    # The recorded version of what is installed, so a revocation of it reaches this install. A catalog head counts only
    # while it is the very bytes of its mirrored version.
    def source_version
      return @package_version if @package_version

      version = @catalog_template.current_version
      version if version&.package_digest == @catalog_template.package_digest
    end

    def create_project!
      @plan.company.projects.create!(
        name: @plan.project_name, owner: @user,
        description: substitute(@package.definition.dig("project", "description")),
        preferred_artifacts_language: @package.definition.dig("project", "preferred_artifacts_language").presence || "en"
      )
    end

    def substitute(value) = Substitution.apply(value, @plan.inputs)

    # Returns the id to reference for a package key: the reused row, or the one
    # created for it. nil when the item was not planned.
    def planned(section, key) = @plan.item(section, key)

    def install_name(section, key) = planned(section, key).install_name

    def reuse?(section, key)
      item = planned(section, key)
      @ids[section][key] = item.existing_id if item.action == "reuse"
      item.action == "reuse"
    end

    # ---- config items -----------------------------------------------------

    def create_config_items
      @package.variables.each do |variable|
        next if reuse?("config_items", variable["name"])

        name = item_name(variable["name"])
        refuse_filling_approved_reference!(name)
        @ids["config_items"][variable["name"]] = @project.config_items.create!(
          name: name, item_type: "variable", value: substitute(variable["value"]), description: variable["description"]
        ).id
      end
      @package.secrets.each do |secret|
        next if @plan.secret_bindings.key?(secret["name"]) || reuse?("config_items", secret["name"])
        next if @secrets[secret["name"]].blank?

        name = item_name(secret["name"])
        refuse_filling_approved_reference!(name)
        @ids["config_items"][secret["name"]] = @project.config_items.create!(
          name: name, item_type: "secret", value: @secrets[secret["name"]], description: secret["description"]
        ).id
      end
    end

    # The name a package's Config Item gets here: its own, or the fresh one the person chose over a same-named item.
    def item_name(name) = planned("config_items", name)&.install_name.presence || name

    # A server or a tool names Config Items by name, so a renamed item is renamed in what reads it too.
    def rename_items(text)
      return text unless text.is_a?(String)

      text.gsub(MCPServer::CONFIG_ITEM_REFERENCE) { "config_item:#{item_name(Regexp.last_match(1))}" }
    end

    # The Config Items a package's connectors read, as the plan bound them. An unbound one is created from the checklist.
    def create_connector_secrets
      @plan.secret_bindings.each_value do |binding|
        case binding.kind
        when "config_item" then @ids["config_items"][binding.name] = binding.config_item_id
        when "value"
          value = @secret_bindings.dig(binding.name, "value").presence || @secrets[binding.name]
          refuse_filling_approved_reference!(binding.install_name)
          @ids["config_items"][binding.name] = @project.config_items.create!(
            name: binding.install_name, item_type: "secret", value: value, description: secret_description(binding.name)
          ).id
        end
      end
    end

    def secret_description(name)
      @plan.packages.lazy.filter_map { |planned| planned.package.secrets.find { |secret| secret["name"] == name } }.first&.dig("description")
    end

    # ---- packages (connectors, operations, modules) ----------------------

    # One install per package version, the dependencies first, each created row proposed and tied to its own install.
    def install_packages(root_install)
      @package_rows = {}
      return [ [], [] ] unless @plan.root_version

      @plan.reused.each_value { |install| @package_rows[install.identifier] = installed_rows(install) }
      installs = []
      records = []
      @plan.packages.each do |planned|
        install = planned.root ? root_install : dependency_install(planned, root_install)
        records.concat(Packages::InstallRecords.new(
          install: install, package: planned.package, items: package_items(planned), user: @user, known: @package_rows,
          secret_names: @plan.secret_bindings.transform_values(&:install_name),
          rows: planned.root ? composite_rows : {}, mcp_servers: planned.root ? mcp_servers_by_name : {}
        ).call)
        planned.version.increment!(:install_count)
        installs << install
      end
      [ installs, records.sort_by.with_index { |record, index| [ RECORD_ORDER.index(record.class.name), index ] } ]
    end

    def dependency_install(planned, root_install)
      version = planned.version
      @project.template_installs.create!(
        installed_by: @user, namespace: version.namespace, slug: version.slug, version: version.version, commit_sha: version.commit_sha,
        package_digest: version.package_digest, package_version: version, required_by: root_install,
        idempotency_key: "#{@idempotency_key}:#{version.ref}"
      )
    end

    def package_items(planned)
      items = @plan.items.select { |item| item.package == planned.identifier }
      { connectors: items.select { |item| item.section == "api_connectors" }.index_by(&:key),
        modules: items.select { |item| item.section == "modules" }.index_by(&:key) }
    end

    def installed_rows(install)
      connectors = ApiConnector.for_project(@project).where(template_install: install).includes(:api_operations).to_a
      names = install.package_version.to_package.api_connectors.to_h { |entry| [ entry["key"], entry["name"] ] }
      { connectors: connectors.index_by(&:package_key), names: names,
        operations: connectors.flat_map { |connector| connector.api_operations.map { |operation| [ [ connector.package_key, operation.name ], operation ] } }.to_h,
        modules: ModuleDefinition.for_project(@project).where(template_install: install).index_by { |definition| "#{definition.namespace}/#{definition.slug}@#{definition.version}" } }
    end

    def composite_rows
      { agents: @ids["agents"], tools: @ids["tools"], skills: @ids["skills"], mcp_servers: @ids["mcp_servers"],
        assets: @ids["assets"], config_items: @ids["config_items"] }
    end

    def mcp_servers_by_name
      @package.section("mcp_servers").each_with_object({}) do |entry, found|
        id = @ids["mcp_servers"][entry["key"]]
        name = entry.dig("custom", "name") || entry.dig("connector", "name")
        found[name] = MCPServer.find(id) if id && name
      end
    end

    def audit_package_installs(installs, records)
      return unless @plan.root_version

      trust = @plan.permissions.packages.to_h { |row| [ row[:ref], row[:trust] ] }
      installs.each do |install|
        version = install.package_version
        own = records.select { |record| record.template_install_id == install.id }.group_by { |record| record.class.name }
        Audit.create!(
          auditable: install, associated: @project, user: @user, username: @user.email, action: "package.installed",
          audited_changes: { "ref" => version.ref, "digest" => version.package_digest, "trust" => trust[version.ref],
                             "permissions_digest" => @plan.permissions.digest, "required_by" => install.required_by&.package_version&.ref,
                             "created" => own.transform_values(&:size) },
          comment: "#{@user.email}: installed #{version.ref}"
        )
      end
    end

    # A new item an approved server already names would change what that server sends, so a tool may not create it.
    def refuse_filling_approved_reference!(name)
      return unless @proposal && MCPServer.approved_using_config_item(@project, name).any?

      raise SecretWritten, "#{Authoring::ToolText.line(name, max: 60)} is used by an approved MCP server of this project; " \
                           "ask the user to add it in Config Items."
    end

    # ---- board ------------------------------------------------------------

    def create_board
      board = @project.board
      columns = Array(@package.board&.dig("columns"))
      to_create = columns.select { |column| @plan.column_map[column["key"]] == "create" }
      case @plan.board_action
      when "create"
        board = Board.create_from_columns(project: @project, name: @package.board["name"].presence || "Board",
                                          columns: to_create.map { |c| board_column_attributes(c) })
      when "merge"
        position = board.board_columns.maximum(:position).to_i
        to_create.each { |column| board.board_columns.create!(board_column_attributes(column).merge(position: position += 1)) }
      end

      columns.each do |column|
        target = @plan.column_map[column["key"]]
        @ids["columns"][column["key"]] = target == "create" ? board.board_columns.find_by!(name: column["name"]).id : target
      end
    end

    def board_column_attributes(column) = { name: column["name"], purpose: substitute(column["purpose"]) }

    # ---- resources --------------------------------------------------------

    def create_assets
      @package.section("assets").each do |entry|
        next if reuse?("assets", entry["key"])

        asset = @project.assets.create!(name: install_name("assets", entry["key"]), folder: entry["folder"].presence,
                                        tags: Array(entry["tags"]), created_by: @user)
        attach_file(asset, entry["path"])
        @ids["assets"][entry["key"]] = asset.id
      end
    end

    def attach_file(asset, path)
      bytes = @package.file(path)
      filename = File.basename(path)
      file = Tempfile.new([ "template-asset-", File.extname(filename) ])
      file.binmode
      file.write(bytes)
      file.rewind
      file.define_singleton_method(:original_filename) { filename }
      AssetVersion.create!(asset: asset, uploaded_by: @user, file: file, file_size: bytes.bytesize,
                           content_type: Marcel::MimeType.for(name: filename))
    ensure
      file&.close!
    end

    def create_agents
      @package.section("agents").each do |entry|
        next if reuse?("agents", entry["key"])

        attrs = entry.slice("title", "icon").merge(
          "name" => install_name("agents", entry["key"]),
          "persona" => substitute(entry["persona"]),
          "principles" => substitute(entry["principles"]),
          "communication_style" => substitute(entry["communication_style"])
        )
        @ids["agents"][entry["key"]] = @builder.agent!(attrs).id
      end
    end

    def create_skills
      @package.section("skills").each do |entry|
        next if reuse?("skills", entry["key"])

        path = entry["path"] || entry.dig("snapshot", "path")
        content = @package.file(path).to_s.dup.force_encoding(Encoding::UTF_8)
        markdown = Skills::SkillMarkdown.parse(content)
        # The skill directory as reviewed. A skill with no `files` would make the
        # session run `npx skills add`, i.e. install whatever upstream holds today.
        skill_files = { "SKILL.md" => markdown.content }
        Array(entry["files"]).each { |file| skill_files[file["path"]] = @package.file(file["from"]).to_s.dup.force_encoding(Encoding::UTF_8) }
        attrs = { name: install_name("skills", entry["key"]), title: markdown.name || entry["key"],
                  description: markdown.description, content: markdown.content, files: skill_files }
        if entry["registry"]
          source = entry["registry"].split("@").first
          attrs.merge!(origin: "registry", package: entry["registry"], source: source,
                       source_url: "https://github.com/#{source}", content_hash: entry.dig("snapshot", "sha256"))
        else
          attrs[:origin] = "manual"
        end
        @ids["skills"][entry["key"]] = @builder.skill!(attrs).id
      end
    end

    def create_tools
      @package.section("tools").each do |entry|
        if entry["platform"]
          @ids["tools"][entry["key"]] = @plan.platform_tools.fetch(entry["platform"]).id
          next
        end
        next if reuse?("tools", entry["key"])

        attrs = entry.slice("display_name", "description", "docker_image", "command", "input_schema",
                            "required_config_items", "requires_integration")
                     .merge("name" => install_name("tools", entry["key"]), "execution_mode" => "container")
        attrs["required_config_items"] = Array(attrs["required_config_items"]).map { |name| item_name(name) } if attrs.key?("required_config_items")
        files = Array(entry["files"]).map { |f| { path: f["path"], content: @package.file(f["from"]).to_s } }
        @ids["tools"][entry["key"]] = @builder.tool!(attrs, files: files).id
      end
    end

    def create_mcp_servers
      @package.section("mcp_servers").each do |entry|
        if entry["internal"]
          @ids["mcp_servers"][entry["key"]] = @plan.internal_servers.fetch(entry["internal"]).id
          next
        end
        next if reuse?("mcp_servers", entry["key"])

        @ids["mcp_servers"][entry["key"]] = (entry["connector"] ? install_connector(entry) : install_custom_server(entry)).id
      end
    end

    def install_connector(entry)
      connector = entry["connector"]
      manifest = JSON.parse(@package.file(connector.dig("manifest", "path")))
      MCP::ConnectorInstaller.create_from_manifest(
        project: @project, manifest: manifest, target_id: connector["target"],
        values: connector["values"].to_h.transform_values { |v| rename_items(substitute(v)) }, fallback_name: connector["name"],
        actor: @actor, install: @install, **server_door
      )
    end

    def install_custom_server(entry)
      custom = entry["custom"]
      attributes = {
        name: install_name("mcp_servers", entry["key"]),
        description: custom["description"], transport: custom["transport"],
        url: rename_items(substitute(custom["url"])), command: custom["command"],
        args: Array(custom["args"]).map { |arg| rename_items(substitute(arg)) },
        headers: custom["headers"].to_h.transform_values { |v| rename_items(substitute(v)) },
        env: custom["env"].to_h.transform_values { |v| rename_items(substitute(v)) },
        auth_type: custom["auth_type"].presence || "none"
      }
      refuse_written_secrets!(attributes) if @proposal
      @builder.mcp_server!(attributes, install: @install, **server_door)
    end

    # A tool's inputs are substituted into the server, so they get the install_connector rule: no credential value, a
    # credential-named key carries only a Config Item reference, and a reference names an item of the project or one
    # this package declares.
    def refuse_written_secrets!(attributes)
      known = ConfigItem.visible_for_project(@project).pluck(:name) | @package.config_item_names.map { |name| item_name(name) }
      texts = [ attributes[:url], *attributes[:args] ].map { |text| [ nil, text ] } + attributes[:headers].to_a + attributes[:env].to_a
      texts.each do |key, text|
        text = text.to_s
        label = Authoring::ToolText.line(key || attributes[:name], max: 60)
        credential_key = key.to_s.match?(MCP::ConnectorAttributes::CREDENTIAL_NAME) && text.present? &&
                         !text.match?(MCP::ConnectorInstaller::SECRET_REFERENCE)
        if credential_key || Authoring::CredentialScan.credential?(text)
          raise SecretWritten, "#{label} can't carry a credential value. Name a Config Item instead (config_item:NAME)."
        end

        missing = text.scan(MCPServer::CONFIG_ITEM_REFERENCE).flatten - known
        raise SecretWritten, "#{label} names Config Item #{Authoring::ToolText.line(missing.first, max: 60)}, which does not exist in this project" if missing.any?
      end
    end

    # A server points somewhere and carries secret references, so it is only created through a door. A tool's proposal
    # and a web install for review leave it switched off until a person approves it; only "Install and enable", the
    # person's reviewer token on the plan digest they confirmed, creates it approved.
    def server_door
      raise ArgumentError, "pass either reviewer: (a web caller) or proposal: (a tool) to install a template with MCP servers" if @reviewer.nil? == @proposal.nil?
      raise ArgumentError, "the reviewer is not the installing user" if @reviewer && !Authoring::Review.reviewer_for?(@reviewer, @user)
      return { proposal: @proposal } if @proposal
      return { proposal: { user: @user, install: @install } } unless @enable_servers && @confirmed_digest

      { reviewer: @reviewer }
    end

    # ---- workflows --------------------------------------------------------

    def create_workflows
      @step_ids = {}
      bodies_first(@package.section("workflows")).each do |entry|
        base = entry["base"].to_h
        workflow = @project.workflows.new(
          name: install_name("workflows", entry["key"]), description: substitute(entry["description"]),
          budget_cents: entry["budget_cents"],
          config: {
            "base_tool_ids" => ids("tools", base["tools"]), "base_skill_ids" => ids("skills", base["skills"]),
            "base_mcp_server_ids" => ids("mcp_servers", base["mcp_servers"]),
            "base_asset_ids" => ids("assets", base["assets"]),
            "base_config_item_ids" => ids("config_items", base["config_items"]),
            "base_repository_ids" => [], "inherit_all_project_resources" => false
          }
        )
        workflow.config = workflow.config.merge("inputs" => install_run_inputs(entry["run_inputs"])) if entry["run_inputs"].present?
        Versions.save!(workflow, actor: @actor) do
          workflow.save!
          @step_ids[entry["key"]] = create_steps(workflow, entry["steps"])
        end
        @ids["workflows"][entry["key"]] = workflow.id
      end
    end

    # A Run a workflow step is saved with the id of the workflow it runs, so every body is created before the workflow
    # that runs it. The validator refuses a cycle; `seen` keeps a hostile one from looping.
    def bodies_first(entries)
      by_key = entries.index_by { |entry| entry["key"] }
      ordered = []
      seen = Set.new
      visit = lambda do |entry|
        next unless seen.add?(entry["key"])

        Array(entry["steps"]).each { |step| (body = by_key[step.dig("kind_config", "workflow")]) && step["kind"] == "run_workflow" && visit.call(body) }
        ordered << entry
      end
      entries.each(&visit)
      ordered
    end

    def install_run_inputs(inputs)
      inputs.map { |input| input.key?("default") ? input.merge("default" => substitute(input["default"])) : input }
    end

    # A v2 package carries a block instance as a string and its wiring by step key; a v1 package has neither, and a
    # stray composite in one is ignored.
    def create_steps(workflow, entries)
      canvas = canvas_package?
      instances = Hash.new { |hash, name| hash[name] = SecureRandom.uuid }
      steps = entries.each_with_index.to_h do |entry, index|
        settings = entry.slice(*STEP_SETTINGS)
        settings["kind_config"] = install_action_config(settings["kind_config"]) if entry["kind"] == "action"
        settings["kind_config"] = settings["kind_config"].to_h.except("reviewer_placeholder") if entry["kind"] == "approval"
        settings["kind_config"] = settings["kind_config"].to_h.slice("budget_cents", "output_name") if entry["kind"] == "run_workflow"
        if canvas && (composite = entry["composite"])
          check_installed_block!(composite["ref"]) unless Modules::Manifest.split_ref(composite["ref"])&.first == Modules::Registry::BUILTIN_NAMESPACE
          settings["composite"] = composite.merge("instance" => instances[composite["instance"]])
        end
        step = workflow.steps.create!(
          settings.merge(
            "name" => entry["name"], "position" => index + 1, "instructions" => substitute(entry["instructions"]),
            "agent_id" => entry["agent"] && @ids["agents"].fetch(entry["agent"]),
            "tool_ids" => ids("tools", entry["tools"]), "skill_ids" => ids("skills", entry["skills"]),
            "mcp_server_ids" => ids("mcp_servers", entry["mcp_servers"]), "asset_ids" => ids("assets", entry["assets"]),
            "config_item_ids" => ids("config_items", entry["config_items"]), "repository_ids" => []
          )
        )
        Array(entry["sub_steps"]).each_with_index do |sub, sub_index|
          step.sub_steps.create!(name: sub["name"], instructions: substitute(sub["instructions"]),
                                 required: sub.fetch("required", true), position: sub_index + 1)
        end
        collect_reviewer_placeholder(workflow, step, entry) if canvas
        [ entry["key"], step ]
      end
      step_ids = steps.transform_values(&:id)
      entries.each do |entry|
        attrs = {}
        attrs[:depends_on_step_ids] = entry["depends_on"].map { |key| step_ids.fetch(key) } if entry["depends_on"].present?
        step = steps[entry["key"]]
        if canvas && step.composite && entry["port_bindings"]
          attrs[:port_bindings] = Modules::PortBindings.remap(entry["port_bindings"]) { |key| step_ids.fetch(key) }
        end
        instructions = install_references(step.instructions, step_ids)
        attrs[:instructions] = instructions if instructions != step.instructions
        installed = install_arguments(step.kind_config, step_ids) if step.action?
        attrs[:kind_config] = installed if installed && installed != step.kind_config
        if canvas
          attrs[:branch_dependencies] = entry["branch_dependencies"].to_h { |key, branch| [ step_ids.fetch(key).to_s, branch ] } if entry["branch_dependencies"].present?
          attrs[:kind_config] = install_run_workflow_config(entry["kind_config"], step_ids) if entry["kind"] == "run_workflow"
        end
        step.update!(attrs) if attrs.any?
      end
      step_ids
    end

    # The body, the collected steps and the steps the inputs and a For each's list read are in the package by key; the body was
    # created first, so its ids are known.
    def install_run_workflow_config(config, step_ids)
      body_key = config["workflow"]
      installed = Workflows::ForEach.remap(config.except("workflow")) { |key| step_ids.fetch(key) }.merge("workflow_id" => @ids["workflows"].fetch(body_key))
      if config["collect"].present?
        body_steps = @step_ids.fetch(body_key)
        installed["collect"] = config["collect"].map { |entry| entry.merge("step_key" => body_steps.fetch(entry["step_key"]).to_s) }
      end
      installed
    end

    # The reviewers of an approval are never installed; the person installing picks them afterwards.
    def collect_reviewer_placeholder(workflow, step, entry)
      placeholder = entry.dig("kind_config", "reviewer_placeholder")
      return unless entry["kind"] == "approval" && placeholder

      reviewer_placeholders << { step_id: step.id, workflow_id: workflow.id, step_name: step.name,
                                 label: ReviewerLabels.plain(placeholder["label"]) || step.name, required: placeholder["required"] }
    end

    def install_action_config(config)
      config = config.to_h
      check_installed_block!(config["block"]) if config["block"]
      if (message = Actions::FileLinks.package_errors(config["arguments"]).first)
        raise Planner::NotInstallable, "This package can't be installed: #{message}"
      end
      case config["target"]
      when "mcp_tool" then config.except("mcp_server").merge("mcp_server_id" => reviewed_server_id(config["mcp_server"]))
      when "wrapper" then config.merge("tool_id" => @ids["tools"].fetch(config["tool"])).except("tool")
      when "rest_operation" then config.except("api_connector", "api_operation", "package").merge("api_operation_id" => installed_operation(config).id)
      else config
      end
    end

    # An action step may only name a server a person approved, so a template whose actions call its own servers
    # installs with "Install and enable" or not at all.
    def reviewed_server_id(key)
      id = @ids["mcp_servers"].fetch(key)
      return id if MCPServer.where(id: id).where.not(reviewed_at: nil).exists?

      entry = @package.section("mcp_servers").find { |server| server["key"] == key }.to_h
      name = entry.dig("custom", "name") || entry.dig("connector", "name") || key
      raise Planner::NotInstallable, "An action step of this template calls MCP server #{Authoring::ToolText.line(name, max: 60)}, " \
                                     "which would wait for review. Choose Install and enable to approve it as you install."
    end

    # A REST step names its connector by package key (C5); the operation is the one this install created or reused.
    def installed_operation(config)
      identifier = config["package"] || @package.identifier
      @package_rows.dig(identifier, :operations, [ config["api_connector"], config["api_operation"] ]) or
        raise Planner::NotInstallable, "This package can't be installed: no installed REST operation for " \
                                       "#{[ config['package'], config['api_connector'], config['api_operation'] ].compact.join(' / ')}"
    end

    def check_installed_block!(ref)
      return if @package_rows.to_h.each_value.any? { |rows| rows[:modules].key?(ref) }

      raise Planner::NotInstallable, "This package can't be installed: block #{ref} is not installed by it or its dependencies"
    end

    def install_arguments(config, step_ids)
      rewrite = lambda do |text|
        InstructionReferences.rewrite_tokens(text) do |type, body|
          next nil unless type == "output"

          key, name = body.split(":", 2)
          (id = step_ids[key]) && name.present? ? "{{output:#{id}:#{name}}}" : nil
        end
      end
      installed = config.merge("arguments" => Actions::OutputInputs.map_strings(config["arguments"], &rewrite))
      installed["expression"] = rewrite.call(config["expression"]) if config["expression"].is_a?(String)
      installed
    end

    # A package's references carry keys (Templates::Exporter#export_instructions);
    # each becomes the id of the row this install created or reused. A key that
    # was not installed becomes the name it stood for.
    def install_references(text, step_ids)
      InstructionReferences.rewrite_tokens(text) do |type, body|
        case type
        when "asset" then (id = @ids["assets"][body]) ? "{{asset:#{id}}}" : package_name("assets", body)
        when "mcp" then (id = @ids["mcp_servers"][body]) ? "{{mcp:#{id}}}" : package_name("mcp_servers", body)
        when "tool" then (id = @ids["tools"][body]) ? "{{tool:#{id}}}" : package_name("tools", body)
        when "skill" then (id = @ids["skills"][body]) ? "{{skill:#{id}}}" : package_name("skills", body)
        when "config_item" then (id = @ids["config_items"][body]) ? "{{config_item:#{id}}}" : body
        when "step" then (id = step_ids[body]) ? "{{step:#{id}}}" : body
        when "output"
          key, name = body.split(":", 2)
          (id = step_ids[key]) && name.present? ? "{{output:#{id}:#{name}}}" : name.to_s
        end
      end
    end

    def package_name(section, key)
      @package.section(section).find { |entry| entry["key"] == key }&.then { |entry| entry["name"] } || key
    end

    # Keys whose resource was not created (a secret with no value yet) are left
    # out; the checklist fills them in when the user adds the value.
    def ids(section, keys) = Array(keys).filter_map { |key| @ids[section][key] }

    # ---- triggers ---------------------------------------------------------

    # Every trigger is installed inactive (D8): event triggers disabled, column
    # triggers manual. Returns index → created trigger (nil when it could not be
    # created, e.g. its column was not available).
    def create_triggers
      @package.section("triggers").each_with_index.to_h do |entry, index|
        [ index, create_trigger(entry) ]
      end
    end

    def create_trigger(entry)
      workflow = Workflow.find(@ids["workflows"].fetch(entry["workflow"]))
      if entry["kind"] == "column"
        column_id = @ids["columns"][entry["column"]]
        return nil unless column_id

        attributes = { board_column_id: column_id, trigger_mode: "manual", cooldown_seconds: entry["cooldown_seconds"] }
      else
        attributes = entry.slice("name", "event_type", "trigger_mode", "subject_policy", "filter_predicate",
                                 "cooldown_seconds", "status_reporting", "chat_provider",
                                 "verification_strategy", "aixle_changes", "copy_attachments", "clickable_by",
                                 "lock_buttons").symbolize_keys
        attributes[:enabled] = false
        # Templates published before channels were connected per company still name one.
        if entry["kind"] == "chat" && attributes[:filter_predicate].is_a?(Hash)
          attributes[:filter_predicate] = attributes[:filter_predicate].reject { |key, _| TriggerBinding.chat_routing_key?(key) }
        end
        attributes[:subject_title_template] = substitute(entry["subject_title_template"]) if entry["subject_title_template"]
        attributes[:subject_column_id] = @ids["columns"][entry["subject_column"]] if entry["subject_column"]
        attributes[:schedule_config] = { "cron" => substitute(entry["cron"]), "timezone" => entry["timezone"].presence || "UTC" } if entry["cron"]
        if entry["kind"] == "email"
          return nil unless EmailTriggers::Config.configured?

          attributes[:email] = { sender_policy: entry["sender_policy"].presence || "anyone" }
        end
      end
      WorkflowTriggers::Creator.call(project: @project, workflow: workflow, user: @user, kind: entry["kind"],
                                     attributes: attributes.compact)
    end

    # ---- checklist --------------------------------------------------------

    def create_setup_items(install, triggers)
      @plan.checklist.each_with_index do |item, position|
        detail = item[:detail].merge(checklist_detail(item, triggers))
        install.setup_items.create!(kind: item[:kind], ref: item[:ref], position: position, detail: detail)
      end
      # A server the template declares as OAuth needs a sign-in whatever the probe
      # says; the probe job upserts the same ref, so this never doubles up.
      created_server_ids.each do |id|
        server = MCPServer.find(id)
        unless server.reviewed?
          install.setup_items.create!(kind: "review", ref: "review:#{server.id}", position: @plan.checklist.size,
                                      detail: { "server_id" => server.id, "name" => server.name,
                                                "review_path" => Rails.application.routes.url_helpers.company_project_mcp_servers_path(@project, review: server.id, company_slug: @project.company.slug) })
        end
        next unless server.auth_type_oauth?

        install.setup_items.create!(kind: "oauth", ref: "oauth:#{server.id}", position: @plan.checklist.size,
                                    detail: { "server_id" => server.id, "name" => server.name })
      end
      if @plan.board_action == "skip"
        install.setup_items.create!(kind: "board", ref: "board", position: @plan.checklist.size,
                                    detail: { "reason" => "You cannot change this project's board." })
      end
      create_reviewer_items(install)
      create_connect_items(install)
    end

    # One item per approval of a v2 package that named a reviewer role; the person installing picks the people.
    def create_reviewer_items(install)
      reviewer_placeholders.each do |placeholder|
        install.setup_items.create!(kind: "reviewers", ref: "reviewers:#{placeholder[:step_id]}", position: next_position(install),
                                    detail: placeholder.stringify_keys)
      end
    end

    # A connector with an authorization-code sign-in that this install, its dependency installs or the installs it
    # reuses own and nobody has connected yet. When the package installs workflows, only a connector one of their
    # steps calls: one the package carries but no step calls would hold the triggers off for nothing. A package with
    # no workflow (a connector package) lists them all.
    def create_connect_items(install)
      install_ids = [ install.id ] + @project.template_installs.where(required_by_id: install.id).pluck(:id) + @plan.reused.values.map(&:id)
      scope = ApiConnector.for_project(@project).where(template_install_id: install_ids)
      scope = scope.where(id: used_connector_ids) if @ids["workflows"].any?
      scope.order(:id).each do |connector|
        next unless Rest::OauthTokens.needs_connection?(connector)

        install.setup_items.create!(kind: "connect", ref: "connect:#{connector.id}", position: next_position(install),
                                    detail: { "connector_id" => connector.id, "name" => connector.name })
      end
    end

    # The connectors the installed workflows' steps call: a REST action's operation, or the connection a block step is bound to.
    def used_connector_ids
      steps = Step.not_deleted.where(workflow_id: @ids["workflows"].values).to_a
      operation_ids = steps.filter_map { |step| step.kind_config.to_h["api_operation_id"] if step.kind_config.to_h["target"] == "rest_operation" }
      ids = ApiOperation.where(id: operation_ids).pluck(:api_connector_id)
      block_refs = steps.filter_map { |step| step.composite.to_h["ref"] }.uniq
      ids + ModuleDefinition.for_project(@project).where(kind: "block", bound_connection_type: "ApiConnector").select do |block|
        block_refs.include?(block.manifest.values_at("namespace", "slug").join("/") + "@#{block.version}")
      end.map(&:bound_connection_id)
    end

    def next_position(install) = install.setup_items.maximum(:position).to_i + 1

    def created_server_ids
      @package.section("mcp_servers")
              .reject { |entry| entry["internal"] || planned("mcp_servers", entry["key"]).action == "reuse" }
              .map { |entry| @ids["mcp_servers"][entry["key"]] }
    end

    # Where the item's value has to be attached once the user provides it.
    def checklist_detail(item, triggers)
      case item[:kind]
      when "secret"
        name = item[:detail]["package_name"] || item[:detail]["name"]
        { "attach_to" => attach_targets { |refs| refs["config_items"].include?(name) } }
      when "repository" then { "attach_to" => attach_targets { |refs| refs["repositories"].include?(item[:detail]["key"]) } }
      when "trigger" then trigger_detail(item, triggers)
      else {}
      end
    end

    def trigger_detail(item, triggers)
      index = item[:ref].delete_prefix("trigger:").to_i
      entry = @package.section("triggers")[index]
      result = triggers[index]
      return { "missing" => "No board column to bind to" } unless result

      { "record" => result.kind == "column" ? "column" : "binding", "trigger_id" => result.trigger.id,
        "workflow_name" => result.trigger.workflow.name,
        "activate_mode" => entry["trigger_mode"].presence || "auto",
        "webhook_endpoint_id" => result.webhook_endpoint&.id }.compact
    end

    # workflow and step ids whose package entry references the thing
    def attach_targets
      targets = { "workflow_ids" => [], "step_ids" => [] }
      @package.section("workflows").each do |entry|
        workflow = Workflow.find(@ids["workflows"][entry["key"]])
        targets["workflow_ids"] << workflow.id if yield(normalize_refs(entry["base"].to_h))
        entry["steps"].each do |step|
          next unless yield(normalize_refs(step))

          targets["step_ids"] << workflow.steps.find_by!(position: entry["steps"].index(step) + 1).id
        end
      end
      targets
    end

    def normalize_refs(hash) = { "config_items" => Array(hash["config_items"]), "repositories" => Array(hash["repositories"]) }
  end
end
