# frozen_string_literal: true

module Packages
  # Creates the connectors, operations and modules of one package version inside the installer's transaction (C11). Every
  # row is proposed through Authoring::Review.propose_package!: origin "package", disabled, waiting for a person, tied to
  # the install that recorded the version. Nothing here approves.
  #
  # Names in the package are never trusted for ids: a block's `uses.connection` and a composite's keys are resolved to the
  # rows this install created or reused, the block is bound to that connector by id (C4), and a key that maps to no row
  # aborts the install.
  class InstallRecords
    Refused = Class.new(StandardError)

    MODULE_ORDER = %w[type capability block].freeze

    # @param items [Hash] `{connectors: {key => Planner::Item}, modules: {ref => Planner::Item}}` for this package
    # @param secret_names [Hash] package secret name => the Config Item name the connector reads (C10)
    # @param known [Hash] `{identifier => {connectors:, operations:, modules:, names:}}` of the packages installed or reused
    #   so far, `names` being each connector key's name in its package; this package's rows are added to it
    # @param rows [Hash] the composite key maps of Modules::Composite::PackageKeys#to_ids (agents, tools, ...)
    # @param mcp_servers [Hash] MCP server name in the package => the server row this install created or reused
    def initialize(install:, package:, items:, secret_names:, known:, user:, rows: {}, mcp_servers: {})
      @install = install
      @project = install.project
      @package = package
      @items = items
      @secret_names = secret_names
      @known = known
      @user = user
      @rows = rows
      @mcp_servers = mcp_servers
      @created = []
    end

    def call
      @own = @known[@package.identifier] = { connectors: {}, operations: {}, modules: {}, names: {} }
      @package.api_connectors.each { |entry| install_connector(entry) }
      ordered_modules.each { |entry| install_module(entry) }
      @created
    end

    private

    def propose(record)
      Authoring::Review.propose_package!(record, install: @install, user: @user)
      @created << record
      record
    end

    # ---- connectors ---------------------------------------------------------

    def install_connector(entry)
      item = @items[:connectors].fetch(entry["key"])
      if item.action == "reuse"
        connector = ApiConnector.for_project(@project).find(item.existing_id)
        register(entry["key"], connector, connector.api_operations.to_a)
        return
      end

      errors = ConnectorRules.base_url_errors(entry["base_url"], dns: true)
      raise Refused, "#{item.install_name} base_url #{errors.to_sentence}" if errors.any?

      connector = propose(ApiConnector.new(
        scope: @project, name: item.install_name, description: entry["description"], base_url: entry["base_url"],
        auth_type: entry["auth_type"], auth_config: bound_auth_config(entry), default_headers: entry["default_headers"] || {},
        rate_limit: entry["rate_limit"], package_key: entry["key"]
      ))
      operations = Array(entry["operations"]).map do |operation|
        propose(ApiOperation.new(
          api_connector: connector, **operation.slice("name", "http_method", "path", "summary", "description", "effect", "cost_cents", "unit_cost_cents",
                                                "quantity_path").symbolize_keys,
          input_schema: operation["input_schema"] || {}, async_config: operation["async"], pagination_config: operation["pagination"],
          response_files: operation["response_files"]
        ))
      end
      register(entry["key"], connector, operations)
    end

    def bound_auth_config(entry)
      config = (entry["auth_config"] || {}).dup
      ConnectorRules::ITEM_KEYS.fetch(entry["auth_type"].to_s, []).each do |key|
        next unless key.end_with?("item_name", "_item") && config[key].is_a?(String)

        config[key] = @secret_names.fetch(config[key]) { raise Refused, "secret #{config[key]} was not planned" }
      end
      config
    end

    def register(key, connector, operations)
      @own[:connectors][key] = connector
      @own[:names][key] = @package.api_connectors.find { |entry| entry["key"] == key }["name"]
      operations.each { |operation| @own[:operations][[ key, operation.name ]] = operation }
    end

    # ---- modules ------------------------------------------------------------

    def ordered_modules
      entries = @package.modules.sort_by.with_index { |entry, index| [ MODULE_ORDER.index(entry["kind"]) || 3, index ] }
      types, others = entries.partition { |entry| entry["kind"] == "type" }
      blocks, composites = others.partition { |entry| entry["kind"] != "block" || manifest_of(entry).executor != "composite" }
      types_in_dependency_order(types) + blocks + composites
    end

    # A type may name another type of this package with x-type, and is validated against the types already present.
    def types_in_dependency_order(types)
      pending = types.dup
      ordered = []
      until pending.empty?
        refs = pending.map { |entry| entry["ref"] }
        ready = pending.find { |entry| (type_references(manifest_of(entry).schema) & refs).empty? } || pending.first
        ordered << ready
        pending.delete(ready)
      end
      ordered
    end

    def type_references(schema)
      case schema
      when Hash then schema.flat_map { |key, value| key == Modules::Registry::X_TYPE && value.is_a?(String) ? [ value ] : type_references(value) }
      when Array then schema.flat_map { |value| type_references(value) }
      else []
      end
    end

    def manifest_of(entry)
      @manifests ||= {}
      @manifests[entry["ref"]] ||= begin
        bytes = @package.file(entry["path"])
        raise Refused, "#{entry['path']} does not match its sha256" unless bytes && Digest::SHA256.hexdigest(bytes) == entry["sha256"]

        @package.module_manifest(entry)
      end
    end

    def install_module(entry)
      item = @items[:modules].fetch(entry["ref"])
      if item.action == "reuse"
        @own[:modules][entry["ref"]] = ModuleDefinition.for_project(@project).find(item.existing_id)
        return
      end

      data = manifest_of(entry).data.deep_dup
      connection = bind_connection(data) if data["kind"] == "block"
      data["graph"]["steps"] = composite_steps(data["graph"]["steps"]) if data["executor"] == "composite"
      definition = ModuleDefinition.new(scope: @project, manifest: data, source_digest: entry["sha256"])
      definition.bound_connection = connection if connection
      @own[:modules][entry["ref"]] = propose(definition)
    rescue Modules::Manifest::Invalid => e
      raise Refused, "#{entry['ref']}: #{e.message}"
    end

    # The connector the block names, among this package's and its direct dependencies'; its installed name replaces the
    # package's, and the block is bound to it by id.
    def bind_connection(data)
      uses = data["uses"]
      return unless uses.is_a?(Hash) && uses["connection"].is_a?(String)

      connection = case uses["transport"]
      when "rest" then rest_connection(uses["connection"])
      when "mcp" then @mcp_servers[uses["connection"]]
      end
      raise Refused, "#{data['namespace']}/#{data['slug']}@#{data['version']} uses #{uses['connection'].inspect}, which this install has no connector for" unless connection

      uses["connection"] = connection.name
      connection
    end

    def rest_connection(name)
      own = @package.api_connectors.find { |entry| entry["name"] == name }
      return @own[:connectors][own["key"]] if own

      found = dependency_identifiers.filter_map do |identifier|
        @known.dig(identifier, :connectors)&.values&.find { |connector| package_name_of(identifier, connector) == name }
      end
      raise Refused, "#{name.inspect} names connectors of two dependencies" if found.size > 1

      found.first
    end

    def package_name_of(identifier, connector)
      @known.dig(identifier, :names, connector.package_key) || connector.name
    end

    def dependency_identifiers = @package.dependencies.map { |dependency| dependency[:ref].to_s.split("@").first }

    def composite_steps(steps)
      if (message = Actions::FileLinks.graph_errors(steps).first)
        raise Refused, message
      end
      operations = {}
      @own[:operations].each { |(key, name), operation| operations[[ key, name, nil ]] = operation.id }
      dependency_identifiers.each do |identifier|
        @known.dig(identifier, :operations)&.each { |(key, name), operation| operations[[ key, name, identifier ]] = operation.id }
      end
      Modules::Composite::PackageKeys.to_ids(steps, @rows.merge(api_operations: operations))
    rescue Modules::Composite::PackageKeys::Unmapped => e
      raise Refused, e.message
    end
  end
end
