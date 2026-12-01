# frozen_string_literal: true

module Templates
  # Works out what installing a catalog template would do, without doing it:
  # which project, which resources are created, reused or in conflict, what
  # happens to the board, and what the checklist will ask for afterwards.
  #
  # Pure — no writes. The install page renders it, `install_template` returns it
  # while conflicts are unresolved, and Templates::Installer re-runs it inside
  # its transaction and refuses when the result differs from what the user
  # confirmed (design §7.4).
  class Planner
    Error = Class.new(StandardError)
    NotAllowed = Class.new(Error)
    NotInstallable = Class.new(Error)
    StaleTemplate = Class.new(Error)
    InvalidInputs = Class.new(Error)

    # action: create | reuse | conflict (unresolved) | copy (resolved: install as a copy) | error (a module ref that is
    # taken by other content). `package` is the identifier of the package a connector or module comes from.
    Item = Struct.new(:section, :key, :name, :action, :existing_id, :install_name, :package, keyword_init: true) do
      def ref = package ? "#{section}.#{package}.#{key}" : "#{section}.#{key}"
      def to_h = super.compact
    end

    PlannedPackage = Data.define(:version, :package, :root) do
      def identifier = package.identifier
      def ref = version.ref
    end

    # kind: value (a new Config Item holding what the person typed), config_item (an existing one the person picked) or
    # unbound (a name no Config Item holds yet, added from the checklist). A same-named item is never adopted (C10).
    SecretBinding = Data.define(:name, :kind, :install_name, :config_item_id) do
      def descriptor = { kind: kind, install_name: install_name, config_item_id: config_item_id }.compact
    end

    Plan = Struct.new(:catalog_template, :package, :target_kind, :company, :project, :project_name, :inputs,
                      :items, :board_action, :column_map, :warnings, :checklist, :platform_tools,
                      :internal_servers, :root_version, :packages, :reused, :permissions, :secret_bindings, :name_map,
                      :errors, :servers, keyword_init: true) do
      def conflicts = items.select { |item| item.action == "conflict" }
      def resolved? = conflicts.empty? && errors.empty?
      def item(section, key, package: nil) = items.find { |i| i.section == section && i.key == key && i.package == package }
      def dependencies = packages.reject(&:root)

      # What the user confirmed: which package, where, and every create / reuse /
      # copy decision. Input values and the new project's name are left out —
      # they are typed on the same page, and inputs only matter here through the
      # decisions they change, which are in. A package with connectors or modules
      # adds every version it installs or reuses, what they would be allowed to
      # do, the connector names and how each secret is bound.
      def digest
        decisions = [ catalog_template.package_digest, target_kind, project&.id,
                      items.map(&:to_h), board_action, column_map.sort ]
        decisions << package_decisions if root_version
        Digest::SHA256.hexdigest(decisions.to_json)
      end

      def package_decisions
        { "packages" => packages.map { |planned| [ planned.ref, planned.version.package_digest ] },
          "reused" => reused.map { |ref, install| [ ref, install.id, install.package_digest ] }.sort,
          "permissions" => permissions.digest, "names" => name_map.sort.to_h { |id, names| [ id, names.sort.to_h ] },
          "secrets" => secret_bindings.sort.to_h { |name, binding| [ name, binding.descriptor ] } }
      end
    end

    RESOLUTIONS = %w[use_existing copy].freeze
    # Sections whose rows are matched by name in an existing project.
    MATCHED_SECTIONS = %w[agents skills mcp_servers tools assets].freeze

    # @param target [Hash] { company:, project_name: } for a new project, or { project: }
    # @param expected [Hash] { version:, commit_sha: } the page the user saw; nil skips the check
    # @param resolutions [Hash{String => String}] "agents.architect" => "use_existing" | "copy",
    #   and "columns.<key>" => a board column id of the target project
    # @param provided_secrets [Array<String>] names of the secrets the user is supplying now
    # @param require_inputs [Boolean] false lets a required input stay blank: the install page
    #   shows the plan before the user has typed the inputs, which only the install itself needs
    # @param package_version [PackageVersion] install this version (a company's private one) instead of a catalog head
    # @param secret_bindings [Hash{String => Hash}] connector secret name => {"value" => ...} or {"config_item_id" => id}
    # @param lock [Boolean] share-lock the version rows read, as the installer does inside its transaction
    def initialize(user:, target:, catalog_template: nil, package_version: nil, inputs: {}, resolutions: {}, expected: nil,
                   provided_secrets: [], require_inputs: true, secret_bindings: {}, lock: false)
      raise ArgumentError, "pass catalog_template: or package_version:" if catalog_template.nil? == package_version.nil?

      @catalog_template = catalog_template
      @package_version = package_version
      @source = catalog_template || package_version
      @secret_bindings = secret_bindings.to_h.to_h { |name, binding| [ name.to_s, binding.to_h.stringify_keys ] }
      @lock = lock
      @require_inputs = require_inputs
      @user = user
      @target = target.to_h.symbolize_keys
      @raw_inputs = inputs.to_h.stringify_keys
      @resolutions = resolutions.to_h.stringify_keys
      @expected = expected&.to_h&.symbolize_keys
      @provided_secrets = Array(provided_secrets).map(&:to_s)
    end

    # A registry skill is named by its slug, as SkillsRegistryService names it;
    # an authored one by its frontmatter.
    def self.skill_name(package, entry)
      return entry["registry"].to_s.split("@").last if entry["registry"]

      Skills::SkillMarkdown.name(package.file(entry["path"]).to_s.dup.force_encoding(Encoding::UTF_8)) || entry["key"]
    end

    def self.catalog_package?(package) = package.api_connectors.any? || package.modules.any? || package.dependencies.any?

    def call
      if @package_version
        project, company, target_kind = resolve_target!(@package_version)
        raise NotInstallable, "This package was not found" unless @package_version.company_id.nil? || @package_version.company_id == company.id

        check_installable!
        package = Validator.validate!(@package_version.to_package, public_catalog: !@package_version.private?)
      else
        check_installable!
        package = Validator.validate!(@catalog_template.to_package)
        project, company, target_kind = resolve_target!(package)
      end

      plan = Plan.new(
        catalog_template: @source, package: package, target_kind: target_kind,
        company: company, project: project, project_name: new_project_name(company),
        inputs: resolve_inputs!(package), items: [], warnings: [], checklist: [], column_map: {},
        platform_tools: resolve_platform_tools!(package), internal_servers: resolve_internal_servers!(package),
        packages: [], reused: {}, secret_bindings: {}, name_map: {}, errors: [], servers: []
      )
      check_logic_nodes!(package, company)
      plan_packages(plan)
      plan_resources(plan)
      plan_board(plan)
      plan_checklist(plan)
      plan
    rescue Validator::InvalidPackage => e
      raise NotInstallable, "This template is not valid on this installation: #{e.message}"
    end

    private

    # ---- target and preconditions ----------------------------------------

    def check_logic_nodes!(package, company)
      return unless package.section("workflows").any? { |workflow| workflow["steps"].any? { |step| logic_step?(step) } }

      unless Feature.enabled?(:workflow_action_steps, company: company)
        raise NotAllowed, "This package uses Run a workflow or a Condition, which need action steps; they are not enabled for this company."
      end
      return if Feature.enabled?(:workflow_control_nodes, company: company)

      raise NotAllowed, "This package uses logic nodes (a Condition, a branch or Run a workflow), which are not enabled for this company."
    end

    def logic_step?(step)
      step["kind"] == "run_workflow" || step["branch_dependencies"].present? || step.dig("kind_config", "target") == "condition"
    end

    def check_installable!
      raise NotInstallable, "This template has been withdrawn: #{@source.revocation_reason}" if @source.revoked?
      if @catalog_template && (version = @catalog_template.current_version)&.revocation_kind == "revoked"
        raise NotInstallable, "This template was revoked by its publisher and can't be installed: #{version.revocation_reason}"
      end
      raise NotInstallable, "This template needs a newer version of Flow" unless @source.installable?
      return unless @expected

      stale = @expected[:version].present? && @expected[:version].to_i != @source.version
      stale ||= @expected[:commit_sha].present? && @expected[:commit_sha] != @source.commit_sha
      raise StaleTemplate, "This template changed since you opened it — review the new version first" if stale
    end

    def resolve_target!(package)
      if (project = @target[:project])
        raise NotAllowed, "A whole-project template always installs as a new project" if package.kind == "project"
        raise NotAllowed, "You cannot add resources to this project" unless policy(project: project).install_into_project?

        [ project, project.company, "existing_project" ]
      else
        company = @target[:company] or raise Error, "Choose a company or a project to install into"
        raise NotAllowed, "You cannot create projects in this company" unless policy(company: company).create?

        [ nil, company, "new_project" ]
      end
    end

    def policy(project: nil, company: nil)
      context = project ? ProjectContext.new(@user, {}, project: project) : BaseContext.new(@user, {}, company: company)
      Web::Company::TemplateInstallsPolicy.new(context, nil)
    end

    def new_project_name(company)
      return nil if @target[:project]

      base = @target[:project_name].presence || @source.name
      taken = company.projects.where("name = ? OR name LIKE ?", base, "#{Project.sanitize_sql_like(base)} (%)").pluck(:name)
      return base if taken.exclude?(base)

      suffix = 2
      suffix += 1 while taken.include?("#{base} (#{suffix})")
      "#{base} (#{suffix})"
    end

    def resolve_inputs!(package)
      package.inputs.to_h do |input|
        key = input["key"]
        value = @raw_inputs.key?(key) ? @raw_inputs[key] : input["default"]
        value = ActiveModel::Type::Boolean.new.cast(value).to_s if input["type"] == "boolean"
        value = value.to_s
        raise InvalidInputs, "#{input['label']} is required" if @require_inputs && value.blank? && input["required"]
        if input["type"] == "select" && value.present? && Array(input["options"]).exclude?(value)
          raise InvalidInputs, "#{input['label']} must be one of: #{input['options'].join(', ')}"
        end

        [ key, value ]
      end
    end

    # `platform:` tools are code-defined and shared; an installation that does
    # not have one cannot run the template as written.
    def resolve_platform_tools!(package)
      names = package.section("tools").filter_map { |tool| tool["platform"] }
      found = Tool.code_source.not_deleted.where(name: names).index_by(&:name)
      missing = names - found.keys
      raise NotInstallable, "This installation has no platform tool named #{missing.join(', ')}" if missing.any?

      found
    end

    # `internal:` MCP servers are the platform's own (aixle-tools), shared by every project.
    def resolve_internal_servers!(package)
      names = package.section("mcp_servers").filter_map { |server| server["internal"] }
      found = MCPServer.internal_servers.where(name: names).index_by(&:name)
      missing = names - found.keys
      raise NotInstallable, "This installation has no built-in MCP server named #{missing.join(', ')}" if missing.any?

      found
    end

    # ---- resources --------------------------------------------------------

    def plan_resources(plan)
      MATCHED_SECTIONS.each do |section|
        plan.package.section(section).each do |entry|
          next if section == "tools" && entry["platform"]
          next if section == "mcp_servers" && entry["internal"]

          plan.items << plan_item(plan, section, entry)
        end
      end
      plan.package.section("workflows").each do |workflow|
        plan.items << Item.new(section: "workflows", key: workflow["key"], name: workflow["name"], action: "create",
                               install_name: unique_workflow_name(plan, workflow["name"]))
      end
      plan.package.config_item_names.each do |name|
        next if plan.secret_bindings.key?(name)

        plan.items << plan_config_item(plan, name)
      end
      plan.servers = plan.package.section("mcp_servers").reject { |entry| entry["internal"] }.map { |entry| server_view(plan, entry) }
    end

    # A server header, a tool or a step that names a Config Item reads whatever the project holds under that name, so a
    # same-named item is never adopted silently (C10): the person picks it ("use_existing") or a fresh name ("copy"). A
    # variable already holding the very value the package sets is the same item.
    def plan_config_item(plan, name)
      base = { section: "config_items", key: name, name: name }
      existing = plan.project && ConfigItem.for_project(plan.project).find_by(name: name)
      return Item.new(**base, action: "create") unless existing

      variable = plan.package.variables.find { |entry| entry["name"] == name }
      if variable && existing.item_type.to_s == "variable" && existing.value.to_s == substitute(plan, variable["value"]).to_s
        return Item.new(**base, action: "reuse", existing_id: existing.id)
      end

      case @resolutions["config_items.#{name}"]
      when "use_existing" then Item.new(**base, action: "reuse", existing_id: existing.id)
      when "copy" then Item.new(**base, action: "copy", existing_id: existing.id, install_name: free_config_item_name(plan, name))
      else Item.new(**base, action: "conflict", existing_id: existing.id)
      end
    end

    def free_config_item_name(plan, name)
      taken = ConfigItem.for_project(plan.project).pluck(:name).to_set
      plan.items.each { |item| taken << item.install_name if item.section == "config_items" && item.install_name }
      plan.secret_bindings.each_value { |binding| taken << binding.install_name }
      free_item_name(name, taken)
    end

    # Where a server sends what it sends, as the person approves it: the origin it calls, or the command line it
    # launches, and each Config Item (by the name it is installed under) that goes there.
    def server_view(plan, entry)
      attributes = server_attributes(plan, entry)
      destination = if attributes[:transport].to_s == "stdio"
        [ attributes[:command], *Array(attributes[:args]) ].compact.map(&:to_s).join(" ")
      else
        MCPServer.origin_of(attributes[:url])
      end
      names = [ attributes[:url], *Array(attributes[:args]), *attributes[:headers].to_h.values, *attributes[:env].to_h.values ]
              .flat_map { |text| text.to_s.scan(MCPServer::CONFIG_ITEM_REFERENCE).flatten }.uniq
      { key: entry["key"], name: resource_name(plan.package, "mcp_servers", entry), transport: attributes[:transport].to_s,
        destination: destination,
        config_items: names.map { |name| { name: config_item_install_name(plan, name), goes_to: destination } } }
    end

    def server_attributes(plan, entry)
      if (custom = entry["custom"])
        return { transport: custom["transport"], url: substitute(plan, custom["url"]), command: custom["command"],
                 args: Array(custom["args"]).map { |arg| substitute(plan, arg) },
                 headers: custom["headers"].to_h.transform_values { |v| substitute(plan, v) },
                 env: custom["env"].to_h.transform_values { |v| substitute(plan, v) } }
      end

      connector = entry["connector"]
      manifest = connector_manifest(plan.package, entry)
      target = MCP::ConnectorManifest.find_target(manifest, connector["target"]) or return { transport: "", url: nil }
      MCP::ConnectorAttributes.build(manifest: manifest, target: target,
                                     values: connector["values"].to_h.transform_values { |v| substitute(plan, v) })
    rescue MCP::ConnectorAttributes::UnsupportedTargetError
      { transport: "", url: nil }
    end

    def config_item_install_name(plan, name)
      item = plan.item("config_items", name)
      item&.action == "copy" ? item.install_name : name
    end

    def plan_item(plan, section, entry)
      name = resource_name(plan.package, section, entry)
      existing = plan.project && existing_row(plan.project, section, name, entry)
      return Item.new(section: section, key: entry["key"], name: name, action: "create", install_name: name) unless existing
      return Item.new(section: section, key: entry["key"], name: name, action: "reuse", existing_id: existing.id) if same_content?(plan, section, entry, existing)

      case @resolutions["#{section}.#{entry['key']}"]
      when "use_existing" then Item.new(section: section, key: entry["key"], name: name, action: "reuse", existing_id: existing.id)
      when "copy" then Item.new(section: section, key: entry["key"], name: name, action: "copy", existing_id: existing.id,
                                install_name: copy_name(plan.project, section, name))
      else Item.new(section: section, key: entry["key"], name: name, action: "conflict", existing_id: existing.id)
      end
    end

    # The name the resource gets in the project, which is what an existing
    # project is matched on.
    def resource_name(package, section, entry)
      case section
      when "agents", "tools", "assets" then entry["name"]
      when "skills" then Planner.skill_name(package, entry)
      when "mcp_servers" then entry.dig("custom", "name") || connector_manifest(package, entry)["title"].presence || entry.dig("connector", "name")
      end
    end

    def existing_row(project, section, name, entry)
      case section
      when "agents" then project.agents.find_by(name: name)
      when "tools" then Tool.for_project(project).not_deleted.where(scope: project).find_by(name: name)
      when "skills" then Skill.for_project(project).where(scope: project).find_by(name: name)
      when "mcp_servers" then MCPServer.for_project(project).where(scope: project).find_by(name: name)
      when "assets" then project.assets.find_by(name: name, folder: entry["folder"].presence)
      end
    end

    def same_content?(plan, section, entry, row)
      case section
      when "agents"
        %w[title persona principles communication_style].all? { |f| row.public_send(f).to_s == substitute(plan, entry[f]).to_s }
      when "skills" then row.content.to_s == skill_markdown(plan.package, entry).content.to_s
      when "tools"
        row.command == entry["command"] && row.docker_image == entry["docker_image"] &&
          row.tool_files.map { |f| [ f.path, f.content ] }.sort ==
            Array(entry["files"]).map { |f| [ f["path"], plan.package.file(f["from"]).to_s ] }.sort
      when "mcp_servers"
        if entry["connector"]
          row.connector_name == entry.dig("connector", "name") && row.connector_version == entry.dig("connector", "version")
        else
          custom = entry["custom"]
          row.url.to_s == substitute(plan, custom["url"]).to_s && row.transport.to_s == custom["transport"] &&
            row.headers.to_h == custom["headers"].to_h.transform_values { |v| substitute(plan, v) } &&
            row.env.to_h == custom["env"].to_h.transform_values { |v| substitute(plan, v) }
        end
      else false
      end
    end

    def substitute(plan, value) = Substitution.apply(value, plan.inputs)

    def copy_name(project, section, name)
      separator = %w[agents tools].include?(section) ? "_" : " "
      candidates = (2..50).map { |n| separator == "_" ? "#{name}_#{n}" : "#{name} (#{n})" }
      candidates.find { |candidate| existing_row(project, section, candidate, {}).nil? } || "#{name}#{separator}#{SecureRandom.hex(2)}"
    end

    def unique_workflow_name(plan, name)
      return name unless plan.project

      taken = plan.project.workflows.active.where("name = ? OR name LIKE ?", name, "#{Workflow.sanitize_sql_like(name)} (%)").pluck(:name)
      return name if taken.exclude?(name)

      suffix = 2
      suffix += 1 while taken.include?("#{name} (#{suffix})")
      "#{name} (#{suffix})"
    end

    # ---- board ------------------------------------------------------------

    # board_action: create | merge | skip (board not writable) | none (no board in the template).
    # column_map: column key → an existing column id, "create", or nil (unavailable).
    def plan_board(plan)
      columns = Array(plan.package.board&.dig("columns"))
      board = plan.project&.board
      plan.board_action =
        if plan.package.board.nil? then "none"
        elsif plan.project.nil? then "create"
        elsif !Web::Company::Projects::BoardsPolicy.new(ProjectContext.new(@user, {}, project: plan.project), board).update?
          "skip"
        elsif board then "merge"
        else "create"
        end
      plan.warnings << "You cannot change this project's board, so the board part of this template is skipped." if plan.board_action == "skip"

      columns.each do |column|
        existing = board&.board_columns&.find_by(id: @resolutions["columns.#{column['key']}"]) if @resolutions["columns.#{column['key']}"].present?
        existing ||= board&.board_columns&.find_by(name: column["name"]) if plan.board_action == "merge"
        plan.column_map[column["key"]] = existing&.id || (%w[create merge].include?(plan.board_action) ? "create" : nil)
      end
    end

    # ---- checklist --------------------------------------------------------

    # What the installer will leave for the user. Items resolved later (an
    # OAuth sign-in found by the post-install probe) are added by the installer.
    def plan_checklist(plan)
      plan.package.secrets.each do |secret|
        next if plan.secret_bindings.key?(secret["name"])
        next if plan.item("config_items", secret["name"])&.action == "reuse" || @provided_secrets.include?(secret["name"])

        name = config_item_install_name(plan, secret["name"])
        detail = secret.slice("name", "description").merge("name" => name)
        detail["package_name"] = secret["name"] if name != secret["name"]
        plan.checklist << { kind: "secret", ref: "secret:#{name}", detail: detail }
      end
      plan.secret_bindings.each_value do |binding|
        next unless binding.kind == "unbound"

        plan.checklist << { kind: "secret", ref: "secret:#{binding.install_name}",
                            detail: { "name" => binding.install_name, "description" => secret_description(plan, binding.name), "connector" => true } }
      end
      connected = plan.project ? Tool.active_integration_providers(plan.project) : company_integration_providers(plan.company)
      Array(plan.package.requires["integrations"]).each do |provider|
        next if connected.include?(provider)

        plan.checklist << { kind: "integration", ref: "integration:#{provider}", detail: { "provider" => provider } }
      end
      Array(plan.package.requires["repositories"]).each do |repo|
        plan.checklist << { kind: "repository", ref: "repository:#{repo['key']}", detail: repo.slice("key", "purpose") }
      end
      plan.package.section("triggers").each_with_index do |trigger, index|
        plan.checklist << { kind: "trigger", ref: "trigger:#{index}", detail: trigger.slice("kind", "workflow", "column", "trigger_mode") }
      end
    end

    def company_integration_providers(company)
      Integration.active.where(company_id: company.id, project_id: nil).distinct.pluck(:provider)
    end

    # ---- packages with connectors and modules (P6) --------------------------

    def plan_packages(plan)
      return unless self.class.catalog_package?(plan.package)
      unless Feature.enabled?(:workflow_action_steps, company: plan.company)
        raise NotAllowed, "This package brings REST connectors or blocks, which need action steps; they are not enabled for this company."
      end

      root = root_version!(plan)
      result = Packages::Resolver.new(root: root, company: plan.company, project: plan.project, lock: @lock).call
      raise NotInstallable, "This package can't be installed: #{result.errors.join('; ')}" if result.errors.any?

      plan.root_version = root
      plan.reused = result.reused
      plan.packages = result.order.map do |version|
        PlannedPackage.new(version: version, package: version == root ? plan.package : version.to_package, root: version == root)
      end
      @taken_connector_names = plan.project ? ApiConnector.for_project(plan.project).pluck(:name).to_set : Set.new
      @planned_refs = {}
      plan.packages.each do |planned|
        planned.package.api_connectors.each { |entry| plan.items << plan_connector(plan, planned, entry) }
        planned.package.modules.each { |entry| plan.items << plan_module(plan, planned, entry) }
      end
      plan.name_map = connector_name_map(plan)
      check_package_references(plan)
      plan_secret_bindings(plan)
      plan.permissions = Packages::Permissions.for(plan.packages.map { |planned| { version: planned.version, package: planned.package } },
                                                   name_map: plan.name_map, project: plan.project,
                                                   bindings: plan.secret_bindings.transform_values(&:descriptor))
    end

    # The version row the package is installed from. A catalog head must be the very bytes of its mirrored version.
    def root_version!(plan)
      root = @package_version || @catalog_template.current_version
      raise NotInstallable, "This package's versions are not mirrored yet; try again after the next catalog sync" unless root
      raise NotInstallable, "This package was not found" unless root.company_id.nil? || root.company_id == plan.company.id
      unless plan.package.digest == root.package_digest && @source.package_digest == root.package_digest
        raise NotInstallable, "This package does not match its recorded version; try again after the next catalog sync"
      end

      root
    end

    def plan_connector(plan, planned, entry)
      base = { section: "api_connectors", key: entry["key"], name: entry["name"], package: planned.identifier }
      same = same_connector(plan.project, planned, entry)
      return Item.new(**base, action: "reuse", existing_id: same.id) if same

      name = entry["name"]
      if @taken_connector_names.exclude?(name)
        @taken_connector_names << name
        return Item.new(**base, action: "create", install_name: name)
      end

      existing = plan.project && ApiConnector.for_project(plan.project).find_by(name: name)
      return Item.new(**base, action: "conflict", existing_id: existing&.id) unless @resolutions["api_connectors.#{planned.identifier}.#{entry['key']}"] == "copy"

      copy = connector_copy_name(name, planned.package.namespace)
      @taken_connector_names << copy
      Item.new(**base, action: "copy", existing_id: existing&.id, install_name: copy)
    end

    # A connector an earlier install of these very bytes created, still as the package describes it.
    def same_connector(project, planned, entry)
      return unless project

      ApiConnector.for_project(project).where(package_key: entry["key"], rejected_at: nil, package_revoked_at: nil)
                  .joins(:template_install)
                  .where(template_installs: { namespace: planned.package.namespace, slug: planned.package.slug,
                                              package_digest: planned.version.package_digest, uninstalled_at: nil })
                  .detect { |connector| connector_matches?(connector, entry) }
    end

    def connector_matches?(connector, entry)
      return false unless connector.base_url == entry["base_url"].to_s.sub(%r{/+\z}, "") && connector.auth_type == entry["auth_type"] &&
                          connector.default_headers.to_h == entry["default_headers"].to_h &&
                          connector.rate_limit.to_h == entry["rate_limit"].to_h

      operations = connector.api_operations.where(rejected_at: nil, package_revoked_at: nil).index_by(&:name)
      Array(entry["operations"]).all? do |operation|
        found = operations[operation["name"]]
        found && [ found.http_method, found.path, found.effect ] == operation.values_at("http_method", "path", "effect")
      end
    end

    def connector_copy_name(name, namespace)
      candidates = [ "#{name} (#{namespace})" ] + (2..50).map { |n| "#{name} (#{namespace} #{n})" }
      candidates.find { |candidate| @taken_connector_names.exclude?(candidate) } || "#{name} (#{SecureRandom.hex(3)})"
    end

    # A module ref can't be renamed: the same bytes from the same package are reused, anything else is an error.
    def plan_module(plan, planned, entry)
      base = { section: "modules", key: entry["ref"], name: entry["ref"], package: planned.identifier }
      if (other = @planned_refs[[ entry["kind"], entry["ref"] ]])
        plan.errors << "#{entry['ref']} is in both #{other} and #{planned.identifier}"
        return Item.new(**base, action: "error")
      end
      @planned_refs[[ entry["kind"], entry["ref"] ]] = planned.identifier

      namespace, slug, version = Modules::Manifest.split_ref(entry["ref"])
      existing = plan.project && ModuleDefinition.for_project(plan.project)
                                                 .find_by(kind: entry["kind"], namespace: namespace, slug: slug, version: version)
      return Item.new(**base, action: "create") unless existing

      if existing.source_digest == entry["sha256"] && existing.template_install&.identifier == planned.identifier &&
         !existing.rejected? && !existing.package_revoked?
        return Item.new(**base, action: "reuse", existing_id: existing.id)
      end

      plan.errors << "#{entry['ref']} is already in this project with other content; a module version can't be replaced"
      Item.new(**base, action: "error", existing_id: existing.id)
    end

    def connector_name_map(plan)
      plan.items.select { |item| item.section == "api_connectors" }.each_with_object({}) do |item, map|
        name = item.action == "reuse" ? ApiConnector.find(item.existing_id).name : item.install_name
        (map[item.package] ||= {})[item.key] = name if name
      end
    end

    # The names a package uses across packages (C4, C5) must exist in its direct dependencies, which the validator can't see.
    def check_package_references(plan)
      packages = plan.packages.to_h { |planned| [ planned.identifier, planned.package ] }
      plan.reused.each_value { |install| packages[install.identifier] ||= install.package_version.to_package }
      plan.packages.each do |planned|
        own = planned.package
        dependencies = own.dependencies.map { |dependency| dependency[:ref].to_s.split("@").first }.filter_map { |id| packages[id] }
        own.modules.each { |entry| check_block_connection(plan, own, entry, dependencies) }
        own.section("workflows").each do |workflow|
          workflow["steps"].select { |step| step["kind"] == "action" }.each do |step|
            check_step_target(plan, own, "#{workflow['key']}.#{step['key']}", step["kind_config"].to_h, packages, dependencies)
          end
        end
      end
    end

    def check_block_connection(plan, own, entry, dependencies)
      manifest = own.module_manifest(entry)
      uses = manifest.uses.to_h
      return unless manifest.kind == "block" && uses["transport"] == "rest" && uses["connection"]
      return if own.api_connectors.any? { |connector| connector["name"] == uses["connection"] }

      owners = dependencies.count { |dependency| dependency.api_connectors.any? { |connector| connector["name"] == uses["connection"] } }
      return if owners == 1

      plan.errors << "#{entry['ref']} uses #{uses['connection'].inspect}, which #{owners.zero? ? 'none' : 'more than one'} of its packages has"
    end

    def check_step_target(plan, own, where, config, packages, dependencies)
      if config["target"] == "rest_operation"
        owner = config["package"] ? packages[config["package"]] : own
        connector = owner&.api_connectors&.find { |entry| entry["key"] == config["api_connector"] }
        unless connector && Array(connector["operations"]).any? { |operation| operation["name"] == config["api_operation"] }
          plan.errors << "step #{where} targets #{[ config['package'], config['api_connector'], config['api_operation'] ].compact.join(' / ')}, which no package has"
        end
      end
      ref = config["block"]
      return if ref.nil? || ([ own ] + dependencies).any? { |package| package.modules.any? { |entry| entry["ref"] == ref } }

      plan.errors << "step #{where} uses block #{ref}, which neither this package nor its dependencies has"
    end

    def plan_secret_bindings(plan)
      created = plan.items.select { |item| item.section == "api_connectors" && item.action != "reuse" }
      names = created.flat_map do |item|
        entry = plan.packages.find { |planned| planned.identifier == item.package }.package.api_connectors.find { |e| e["key"] == item.key }
        Packages::ConnectorRules.secret_names(entry["auth_type"], entry["auth_config"])
      end.uniq
      visible = plan.project ? ConfigItem.visible_for_project(plan.project) : ConfigItem.none
      taken = visible.pluck(:name).to_set
      names.each do |name|
        chosen = @secret_bindings.fetch(name, {})
        plan.secret_bindings[name] =
          if chosen.key?("config_item_id")
            item = visible.find_by(id: chosen["config_item_id"])
            raise InvalidInputs, "#{name} can only be bound to a Config Item of this project" unless item

            SecretBinding.new(name: name, kind: "config_item", install_name: item.name, config_item_id: item.id)
          else
            install_name = free_item_name(name, taken)
            taken << install_name
            kind = chosen["value"].present? || @provided_secrets.include?(name) ? "value" : "unbound"
            SecretBinding.new(name: name, kind: kind, install_name: install_name, config_item_id: nil)
          end
      end
    end

    def free_item_name(name, taken)
      return name if taken.exclude?(name)

      (2..99).map { |n| "#{name}_#{n}" }.find { |candidate| taken.exclude?(candidate) } || "#{name}_#{SecureRandom.hex(3).upcase}"
    end

    def secret_description(plan, name)
      plan.packages.lazy.filter_map { |planned| planned.package.secrets.find { |secret| secret["name"] == name } }.first&.dig("description")
    end

    # ---- package helpers --------------------------------------------------

    def skill_markdown(package, entry)
      path = entry["path"] || entry.dig("snapshot", "path")
      Skills::SkillMarkdown.parse(package.file(path).to_s.dup.force_encoding(Encoding::UTF_8))
    end

    def connector_manifest(package, entry)
      JSON.parse(package.file(entry.dig("connector", "manifest", "path")).to_s)
    rescue JSON::ParserError
      {}
    end
  end
end
