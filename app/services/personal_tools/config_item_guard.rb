# frozen_string_literal: true

module PersonalTools
  # An approved MCP server resolves its Config Item references at launch, so a value is part of where the server sends
  # its secrets. A tool may not change, delete or shadow an item such a server uses: that would re-point an approved
  # server without a person seeing it.
  module ConfigItemGuard
    private

    def approved_server_refusal(project, name)
      servers = MCPServer.approved_using_config_item(project, name)
      return nil if servers.empty?

      names = servers.map { |server| Authoring::ToolText.line(server.name, max: 60) }.join(", ")
      "#{Authoring::ToolText.line(name, max: 60)} is used by the approved MCP server #{names}. A tool can't change what " \
        "an approved server sends; ask the user to change it in Config Items."
    end
  end
end
