# frozen_string_literal: true

module Modules
  # A block names its connector or MCP server in uses.connection, and names are unique only among unarchived rows. The row
  # the name resolved to when a person reviewed the block is kept by id on the definition, so a row that later takes the
  # name (after an archive or a rename) is not what the block calls.
  module ConnectionBinding
    module_function

    def resolve(project, manifest)
      uses = manifest.is_a?(Hash) ? manifest["uses"] : nil
      return unless project.is_a?(Project) && manifest["kind"] == "block" && uses.is_a?(Hash) && uses["connection"].is_a?(String)

      case uses["transport"]
      when "rest" then ApiConnector.for_project(project).find_by(name: uses["connection"])
      when "mcp" then MCPServer.for_project(project).unarchived.find_by(name: uses["connection"])
      end
    end

    def key_of(transport, connection)
      case transport.class.transport_key
      when :rest then [ "ApiConnector", connection.api_connector_id ]
      when :mcp then [ "MCPServer", connection.id ]
      end
    end
  end
end
