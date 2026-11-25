# frozen_string_literal: true

module Templates
  # A partner source ships declarations only: no container tool and no MCP server that launches a command. Both would run
  # the partner's code on a customer's infrastructure, and an administrator approving a version cannot vet that yet.
  module DeclarativeCheck
    module_function

    # @return [Array<String>] why the package is refused; empty when it is declarative
    def errors(package)
      tools = package.section("tools").select { |tool| tool["platform"].blank? }.map do |tool|
        "tools.#{tool['key']}: a partner package can't ship a container tool (declarative packages only)"
      end
      servers = package.section("mcp_servers").filter_map { |entry| server_error(package, entry) }
      tools + servers
    end

    def server_error(package, entry)
      custom = entry["custom"]
      if custom
        return unless custom["transport"] == "stdio" || custom["command"].present?

        "mcp_servers.#{entry['key']}: a partner package can't ship an MCP server that launches a command (declarative packages only)"
      elsif entry["connector"]
        connector_error(package, entry)
      end
    end

    def connector_error(package, entry)
      connector = entry["connector"]
      target = resolve_target(package, connector)
      return if target && target["kind"] == "remote" && target["transport"] != "stdio"

      reason = target ? "installs a #{target['kind']} target that launches a command" : "has a manifest or target that cannot be resolved"
      "mcp_servers.#{entry['key']}: a partner package can't ship a connector that #{reason} (declarative packages only; only remote targets)"
    end

    def resolve_target(package, connector)
      manifest = JSON.parse(package.file(manifest_path(connector)).to_s)
      MCP::ConnectorManifest.find_target(manifest, connector["target"]) if manifest.is_a?(Hash)
    rescue JSON::ParserError, TypeError
      nil
    end

    # nil when the entry, the connector or its `manifest` is not a hash: such a connector resolves to nothing.
    def manifest_path(connector)
      manifest = connector["manifest"] if connector.is_a?(Hash)
      manifest["path"] if manifest.is_a?(Hash)
    end
  end
end
