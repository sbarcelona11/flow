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
      servers = package.section("mcp_servers").filter_map do |entry|
        custom = entry["custom"]
        next unless custom && (custom["transport"] == "stdio" || custom["command"].present?)

        "mcp_servers.#{entry['key']}: a partner package can't ship an MCP server that launches a command (declarative packages only)"
      end
      tools + servers
    end
  end
end
