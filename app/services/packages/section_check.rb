# frozen_string_literal: true

module Packages
  # What Templates::Validator checks about the sections P6 adds to a package:
  # `api_connectors`, `modules` and `requires.packages`. Everything here reads the
  # package and nothing else (no database, no network): a package is untrusted
  # input, so each rule refuses what it cannot prove safe. Hosts are resolved at
  # install, not here.
  class SectionCheck
    RESERVED_NAMESPACE = "aixle"
    ID_FIELDS = %w[mcp_server_id tool_id api_operation_id].freeze

    # @param public_catalog [Boolean] the package is headed for the public repository,
    #   which can't depend on a company's private packages
    def initialize(package, public_catalog: true)
      @package = package
      @public_catalog = public_catalog
      @errors = []
    end

    def errors
      return limit_errors if limit_errors.any?

      @errors = []
      check_dependencies
      check_connectors
      check_modules
      check_credentials
      check_company_servers unless @public_catalog
      @errors
    end

    # Step targets of C5 (a REST operation, a block) resolved against this package.
    def action_step_errors(config, label)
      errors = []
      if config["target"] == "rest_operation"
        errors.concat(rest_target_errors(config, label))
      elsif config.key?("api_connector") || config.key?("package")
        errors << "#{label}: api_connector and package belong to a REST operation target"
      end
      errors.concat(block_ref_errors(config["block"], label)) if config["block"]
      errors.concat(Actions::FileLinks.package_errors(config["arguments"]).map { |message| "#{label}: #{message}" })
      errors
    end

    private

    def connectors = @package.api_connectors
    def operations_total = connectors.sum { |connector| Array(connector["operations"]).size }

    def limit_errors
      @limit_errors ||= [
        [ connectors.size, :connectors, "REST connectors" ],
        [ operations_total, :operations, "REST operations" ],
        [ @package.modules.size, :modules, "modules" ],
        [ @package.dependencies.size, :packages_per_resolution, "required packages", -1 ]
      ].filter_map do |count, limit, label, offset|
        max = LIMITS.fetch(limit) + offset.to_i
        "a package can have at most #{max} #{label} (this one has #{count})" if count > max
      end
    end

    # A company package is published by any project writer and installed by members of other projects, with no
    # maintainer in between. An MCP server it brought would send that project's Config Items wherever its publisher
    # chose, so only the platform's own servers may come with one.
    def check_company_servers
      @package.section("mcp_servers").each do |entry|
        next if entry["internal"]

        @errors << "mcp_servers.#{entry['key']}: a company package can't bring an MCP server; only built-in ones (internal) are allowed"
      end
    end

    def check_dependencies
      seen = []
      @package.dependencies.each do |dependency|
        ref = dependency[:ref].to_s
        parsed = Modules::Manifest.split_ref(ref)
        if parsed.nil? || parsed[2] > Modules::Manifest::MAX_VERSION || !parsed[1].match?(Templates::Package::NAME_FORMAT)
          @errors << "requires.packages: #{ref.inspect} is not a package reference like namespace/slug@1"
          next
        end

        identifier = "#{parsed[0]}/#{parsed[1]}"
        @errors << "requires.packages: #{identifier} requires the package itself" if identifier == @package.identifier
        @errors << "requires.packages: #{identifier} is listed twice" if seen.include?(identifier)
        seen << identifier
        if dependency[:source] == "company" && @public_catalog
          @errors << "requires.packages: #{ref} comes from a company catalog, which a public package can't depend on"
        end
      end
    end

    def check_connectors
      check_unique(connectors.pluck("name"), "api_connectors names")
      declared = @package.secrets.pluck("name")
      connectors.each do |connector|
        label = "api connector #{connector['key']}"
        check_connection(connector, label, declared)
        check_unique(Array(connector["operations"]).pluck("name"), "#{label} operations")
        Array(connector["operations"]).each do |operation|
          Packages::ConnectorRules.operation_errors(operation, strict: true).each do |attribute, message|
            @errors << "#{label} operation #{operation['name']} #{attribute}: #{message}"
          end
          check_schema_credentials(operation["input_schema"], "#{label} operation #{operation['name']} input_schema")
        end
      end
    end

    def check_connection(connector, label, declared)
      Packages::ConnectorRules.base_url_errors(connector["base_url"], dns: false).each { |message| @errors << "#{label} base_url: #{message}" }
      config = connector["auth_config"] || {}
      Packages::ConnectorRules.auth_config_errors(connector["auth_type"], config, strict: true).each do |message|
        @errors << "#{label} auth_config: #{message}"
      end
      Packages::ConnectorRules.default_header_errors(connector["default_headers"] || {}).each do |message|
        @errors << "#{label} default_headers: #{message}"
      end
      Packages::ConnectorRules.rate_limit_errors(connector["rate_limit"]).each { |message| @errors << "#{label} rate_limit: #{message}" }
      (Packages::ConnectorRules.secret_names(connector["auth_type"], config) - declared).each do |name|
        @errors << "#{label}: secret #{name} is used but not declared in requires.secrets"
      end
    end

    def check_schema_credentials(schema, label)
      found = Modules::Manifest.schema_credential(schema, label) if schema.is_a?(Hash)
      @errors << "#{found} must not carry credentials" if found
    end

    def check_unique(values, label)
      values.tally.select { |_, n| n > 1 }.each_key { |value| @errors << "#{label}: duplicate #{value}" }
    end

    def check_modules
      check_unique(@package.modules.pluck("ref"), "modules refs")
      listed = @package.modules.pluck("path")
      @package.files.each_key do |path|
        @errors << "file #{path} is in modules/ but not listed in modules" if path.start_with?("modules/") && listed.exclude?(path)
      end
      @package.modules.each { |entry| check_module(entry) }
    end

    def check_module(entry)
      label = "module #{entry['ref']}"
      namespace, slug, version = Modules::Manifest.split_ref(entry["ref"])
      return @errors << "#{label}: not a module reference" if namespace.nil?
      return @errors << "#{label}: modules of the #{RESERVED_NAMESPACE} namespace are built in" if namespace == RESERVED_NAMESPACE
      return @errors << "#{label}: its namespace must be this package's (#{@package.namespace})" if namespace != @package.namespace

      expected_path = "modules/#{entry['kind']}/#{slug}@#{version}.json"
      return @errors << "#{label}: path must be #{expected_path}" if entry["path"] != expected_path

      bytes = @package.file(entry["path"])
      return @errors << "file #{entry['path']} is referenced but missing from the package" if bytes.nil?
      return @errors << "file #{entry['path']} does not match its sha256" if Digest::SHA256.hexdigest(bytes) != entry["sha256"]

      manifest = @package.module_manifest(entry)
      check_manifest(manifest, entry, label)
    rescue Modules::Manifest::Invalid => e
      @errors << "#{entry['path']}: #{e.message}"
    end

    def check_manifest(manifest, entry, label)
      @errors << "#{label}: the manifest is a #{manifest.kind}, not a #{entry['kind']}" if manifest.kind != entry["kind"]
      @errors << "#{label}: the manifest says #{manifest.key}" if manifest.key != entry["ref"]
      @errors << "#{label}: its namespace must be this package's (#{@package.namespace})" if manifest.namespace != @package.namespace
      found = CredentialScan.find(manifest.data, entry["path"])
      @errors << "#{found} must not carry credentials" if found
      found = manifest.kind == "type" && Modules::Manifest.schema_credential(manifest.schema, "#{entry['path']}.schema")
      @errors << "#{found} must not carry credentials" if found
      check_connection_name(manifest, label) if manifest.kind == "block"
      check_composite_keys(manifest, label) if manifest.executor == "composite"
    end

    # A block over a connector names it as its package does (C4). A name this package does not declare
    # belongs to a dependency, whose connectors the resolver checks at install.
    def check_connection_name(manifest, label)
      connection = manifest.uses.to_h["connection"]
      return if connection.nil? || @package.dependencies.any?

      known = connectors.pluck("name") + @package.section("mcp_servers").filter_map { |server| server.dig("custom", "name") || server.dig("connector", "name") }
      @errors << "#{label}: it uses #{connection.inspect}, which is not a connector of this package, and the package requires no other" if known.exclude?(connection)
    end

    # A composite names rows by package key. An id means nothing in another project, so one is refused, and a key must
    # name an entry of this package (or, for a REST operation, a dependency's connector).
    def check_composite_keys(manifest, label)
      steps = manifest.data.dig("graph", "steps") || []
      Actions::FileLinks.graph_errors(steps).each { |message| @errors << "#{label}: #{message}" }
      named = Modules::Composite::References.new(nil, steps).lists.reject { |_, ids| ids.empty? }.keys
      named += steps.flat_map { |step| step["kind_config"].to_h.keys & ID_FIELDS }.map { |field| field.delete_suffix("_id") }
      if named.any?
        @errors << "#{label}: its graph names project ids (#{named.uniq.join(', ')}); a package names rows by package key"
        return
      end

      steps.each { |step| check_composite_step_keys(step, "#{label} step #{step['key']}") }
    end

    def check_composite_step_keys(step, where)
      known = { "agent" => "agents", "tools" => "tools", "skills" => "skills", "mcp_servers" => "mcp_servers", "assets" => "assets" }
      known.each do |field, section|
        Array(step[field]).each do |key|
          @errors << "#{where}: #{field.delete_suffix('s')} #{key} is not in this package's #{section}" if @package.section(section).pluck("key").exclude?(key)
        end
      end
      names = @package.variables.pluck("name") + @package.secrets.pluck("name")
      Array(step["config_items"]).each do |name|
        @errors << "#{where}: config item #{name} is neither a variable nor a secret of this package" if names.exclude?(name)
      end
      config = step["kind_config"].to_h
      if config["mcp_server"] && @package.section("mcp_servers").pluck("key").exclude?(config["mcp_server"])
        @errors << "#{where}: MCP server #{config['mcp_server']} is not in this package's mcp_servers"
      end
      @errors.concat(rest_target_errors(config, where)) if config["target"] == "rest_operation"
    end

    def check_credentials
      found = CredentialScan.find(connectors, "api_connectors")
      @errors << "#{found} must not carry credentials" if found
    end

    def rest_target_errors(config, label)
      package = config["package"]
      if package
        return [] if @package.dependencies.any? { |dependency| dependency[:ref].to_s.start_with?("#{package}@") }

        return [ "#{label}: package #{package} is not in requires.packages" ]
      end

      connector = connectors.find { |entry| entry["key"] == config["api_connector"] }
      return [ "#{label}: unknown api connector #{config['api_connector']}" ] unless connector
      return [] if Array(connector["operations"]).any? { |operation| operation["name"] == config["api_operation"] }

      [ "#{label}: api connector #{config['api_connector']} has no operation #{config['api_operation']}" ]
    end

    def block_ref_errors(ref, label)
      return [] if @package.modules.any? { |entry| entry["ref"] == ref } || @package.dependencies.any?

      [ "#{label}: block #{ref} is not in this package, and the package requires no other" ]
    end
  end
end
