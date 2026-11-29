# frozen_string_literal: true

module Packages
  # What installing packages would allow, in the terms a person approves it (C10, C14): the hosts the project would call,
  # which secret goes to which host, what each operation can do, the modules, and who published each package. The
  # summary's digest is part of the plan digest, so an install applies only what the person saw.
  module Permissions
    EFFECT_ORDER = Step::ACTION_EFFECTS.reverse.freeze

    Summary = Data.define(:hosts, :secrets, :operations, :modules, :packages, :trust) do
      def operations_by_effect = operations.group_by { |operation| operation[:effect] }

      def digest = Digest::SHA256.hexdigest(JSON.generate(to_h))
    end

    module_function

    # @param packages [Array<Hash>] `{version: PackageVersion, package: Templates::Package}`, dependencies first
    # @param name_map [Hash] `{identifier => {connector key => installed name}}` for connectors a conflict renamed
    # @param bindings [Hash] `{secret name => descriptor}` as the person bound it; nil when unbound
    def for(packages, name_map:, project:, bindings: {})
      known = known_hosts(project)
      hosts = []
      secrets = []
      operations = []
      modules = []
      packages.each do |source|
        package = source[:package]
        names = name_map.fetch(package.identifier, {})
        package.api_connectors.each do |connector|
          name = names.fetch(connector["key"], connector["name"])
          host = host_of(connector["base_url"])
          hosts << { host: host, connector: name, auth_type: connector["auth_type"], auth_host: false, result_host: false,
                     new_to_project: known.exclude?(host) }
          hosts.concat(auth_host_rows(connector, name, known))
          secret_rows(connector, name, host, bindings).each { |row| secrets << row }
          base_path = path_of(connector["base_url"])
          Array(connector["operations"]).each do |operation|
            AsyncRules.result_hosts(operation["async"]).each do |result_host|
              hosts << { host: result_host, connector: name, auth_host: false, result_host: true, new_to_project: known.exclude?(result_host) }
            end
            row = { connector: name, label: "#{operation['http_method']} #{base_path}#{operation['path']}",
                    effect: operation["effect"], cost_cents: operation["cost_cents"], package: "#{package.identifier}@#{package.version}" }
            row.merge!(unit_cost_cents: operation["unit_cost_cents"], quantity_path: operation["quantity_path"]) if operation["unit_cost_cents"]
            row[:response_file] = ResponseFileRules.summary(operation["response_files"]) if operation["response_files"].present?
            operations << row
          end
        end
        modules.concat(module_rows(package))
      end
      Summary.new(hosts: hosts.uniq, secrets: secrets.uniq, operations: sort(operations), modules: modules,
                  packages: packages.map { |source| package_row(source, packages.last) }, trust: trust(packages.last&.dig(:version)))
    end

    def auth_host_rows(connector, name, known)
      return [] unless connector["auth_type"] == "oauth2" && connector["auth_config"].is_a?(Hash)

      config = connector["auth_config"]
      %w[token_url authorization_url].filter_map { |key| host_of(config[key]).presence }.uniq.map do |auth_host|
        { host: auth_host, connector: name, auth_host: true, scopes: Array(config["scopes"]), result_host: false,
          new_to_project: known.exclude?(auth_host) }
      end
    end

    def secret_rows(connector, name, host, bindings)
      auth_config = connector["auth_config"]
      ConnectorRules::ITEM_KEYS.fetch(connector["auth_type"].to_s, []).filter_map do |key|
        secret = auth_config[key] if auth_config.is_a?(Hash) && Rest::SecretBindings::CONFIG_ITEM_KEYS.include?(key)
        next unless secret.is_a?(String)

        destination = Rest::SecretBindings.destination(key, auth_config: auth_config, base_url: connector["base_url"]).presence || host
        { name: secret, host: destination, connector: name, binding: bindings[secret] }
      end
    end

    def sort(operations)
      operations.each_with_index.sort_by { |operation, index| [ EFFECT_ORDER.index(operation[:effect]) || EFFECT_ORDER.size, index ] }.map(&:first)
    end

    def module_rows(package)
      package.modules.map do |entry|
        manifest = package.module_manifest(entry)
        { ref: entry["ref"], kind: entry["kind"], label: manifest.label, effect: manifest.kind == "block" ? manifest.effect : nil,
          composite: manifest.executor == "composite" }
      end
    end

    def package_row(source, root)
      version = source[:version]
      { ref: version.ref, digest: version.package_digest, trust: trust(version), publisher: publisher(version),
        dependency: !source.equal?(root) }
    end

    def trust(version)
      return nil unless version

      version.trust(namespace_of(version))
    end

    # A company package names the member who published it; a public one, its namespace's publisher.
    def publisher(version)
      return version.published_by&.name if version.private?

      namespace_of(version)&.display_name.presence || version.namespace
    end

    # Which package version a connector, operation or module came from, and its trust; nil for one made in the project.
    def source_of(record)
      version = record.try(:template_install)&.package_version
      version && { ref: version.ref, trust: trust(version) }
    end

    def namespace_of(version) = version.private? ? nil : CatalogNamespace.find_by(name: version.namespace)

    def known_hosts(project)
      return Set.new unless project

      urls = ApiConnector.for_project(project).pluck(:base_url) + MCPServer.for_project(project).where.not(url: nil).pluck(:url)
      urls.to_set { |url| host_of(url) }
    end

    def host_of(url)
      URI.parse(url.to_s).host.to_s.downcase
    rescue URI::InvalidURIError
      ""
    end

    def path_of(url)
      URI.parse(url.to_s).path.to_s.delete_suffix("/")
    rescue URI::InvalidURIError
      ""
    end
  end
end
