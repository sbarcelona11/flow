# frozen_string_literal: true

module PersonalTools
  class UpdateMCPServer < Base
    include MCPServerProposals

    tool do
      display_name "Update MCP Server"
      description "Update a custom MCP server. Managed servers cannot be edited. Any change you make is a proposal: " \
                  "the server is switched off and waits for a person to approve it again in Connectors, MCP servers. " \
                  "You can switch a server off (enabled: false) but never on. Changing url, transport or command to " \
                  "a new address clears the server's stored header and env values and its OAuth connections; a " \
                  "person re-enters them in the MCP servers page."
      audience :user
      tags :resources
      param :project_id, type: :integer, description: "Project id.", required: true
      param :mcp_server_id, type: :integer, description: "MCP server id.", required: true
      param :url, type: :string, description: "URL."
      param :transport, type: :string, description: "Transport.", enum: %w[http sse stdio]
      param :command, type: :string, description: "Command."
      param :description, type: :string, description: "Description."
      param :enabled, type: :boolean, description: "false switches the server off. Only a person can switch it on."
      param :base_version, type: :integer, description: "The version you read (current_version_number). A newer one means someone else saved since, and the update is refused."
    end

    CONTENT = %w[url transport command description].freeze
    SWITCH_ON_REFUSED = "Only a person can switch a server on, in Connectors, MCP servers."

    def execute
      project = find_project!
      authorize!(project, :update?, policy: Web::Company::Projects::MCPServersPolicy, project: project)
      server = project.mcp_servers.where(kind: :custom).unarchived.find_by(id: params[:mcp_server_id])
      return error("Custom MCP server not found in this project") unless server
      return error(SWITCH_ON_REFUSED) if !params[:enabled].nil? && ActiveModel::Type::Boolean.new.cast(params[:enabled])

      attrs = params.slice(*CONTENT).reject { |_, v| v.nil? }
      return switch_off(server) if attrs.empty? && !params[:enabled].nil?
      return error("No fields to update") if attrs.empty?

      resubmit(project, server, attrs)
    rescue AuthoringDoor::InvalidInput, Authoring::Review::Rejected, Authoring::Review::Archived => e
      error(e.message)
    rescue ActiveRecord::RecordInvalid => e
      error("Failed to update MCP server: #{e.message}")
    end

    private

    def switch_off(server)
      Versions.save!(server, actor: version_actor, base_version: base_version) { server.update!(enabled: false) }
      success(id: server.id, name: untrusted(server.name, max: 80), updated_fields: [ "enabled" ], enabled: false,
              status: server.review_state == "waiting" ? "waiting for review" : server.review_state)
    end

    def resubmit(project, server, attrs)
      checked_server_text!(attrs)
      moved = false
      Versions.save!(server, actor: version_actor, base_version: base_version) do
        Authoring::Review.resubmit!(server, **proposal_door) do
          server.assign_attributes(attrs)
          moved = server.destination_changed?
        end
      end
      success(waiting_for_review(project, server).merge(updated_fields: attrs.keys, secrets_cleared: moved))
    end
  end
end
