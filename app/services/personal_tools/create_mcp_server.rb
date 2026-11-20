# frozen_string_literal: true

module PersonalTools
  class CreateMCPServer < Base
    include MCPServerProposals

    tool do
      display_name "Create MCP Server"
      description "Propose a custom MCP server in a project. It is created switched off and waiting for review: " \
                  "nothing connects to it, and no agent or workflow uses it, until a person approves it in " \
                  "Connectors, MCP servers. You cannot approve or enable it. Never put a secret in the URL or command."
      audience :user
      tags :resources
      param :project_id, type: :integer, description: "Project id.", required: true
      param :name, type: :string, description: "Server name (shown in the UI; normalized to a lowercase identifier for agents).", required: true
      param :url, type: :string, description: "Server URL (http/sse transports)."
      param :transport, type: :string, description: "Transport.", enum: %w[http sse stdio]
      param :command, type: :string, description: "Command (stdio transport)."
      param :description, type: :string, description: "What the server provides."
    end

    ATTRS = %w[name url transport command description].freeze

    def execute
      project = find_project!
      authorize!(project, :create?, policy: Web::Company::Projects::MCPServersPolicy, project: project)
      attrs = params.slice(*ATTRS).compact
      checked_server_text!(attrs)

      server = project.mcp_servers.new(attrs.merge(kind: :custom))
      Versions.save!(server, actor: version_actor) { Authoring::Review.propose!(server, **proposal_door) }
      success(waiting_for_review(project, server).merge(kind: server.kind, transport: server.transport))
    rescue AuthoringDoor::InvalidInput => e
      error(e.message)
    rescue ActiveRecord::RecordInvalid => e
      error("Failed to create MCP server: #{e.message}")
    end
  end
end
