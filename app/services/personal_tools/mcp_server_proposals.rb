# frozen_string_literal: true

module PersonalTools
  # The MCP server tools sit in front of the review gate like the REST tools, but are not behind the
  # workflow_action_steps flag: agent sessions use MCP servers whatever that flag says. A server a tool creates,
  # installs or changes is a proposal, switched off until a person approves it in Connectors, MCP servers.
  module MCPServerProposals
    include AuthoringDoor

    NEXT_STEP = "Nothing connects to this server and no agent or workflow can use it yet. Tell the user to open " \
                "review_url (Connectors, MCP servers) and approve it; the review shows where it connects and which " \
                "secret goes there (see secret_goes_to). You cannot approve or enable it."
    CREDENTIAL_QUERY = /#{MCP::ConnectorAttributes::CREDENTIAL_NAME}|\Aauth\z/i

    private

    def waiting_for_review(project, server)
      { notice: Authoring::ToolText::NOTICE, id: server.id, name: untrusted(server.name, max: 80),
        status: "waiting for review", enabled: false, secret_goes_to: secret_lines(server),
        review_url: url_helpers.company_project_mcp_servers_url(project, review: server.id, company_slug: project.company.slug,
                                                                                    **URL_OPTIONS.call),
        next_step: NEXT_STEP }
    end

    # Text the tool is given about where a server connects and what it runs: no credential value, and no URL query
    # parameter named like one, whatever its value looks like.
    def checked_server_text!(attrs)
      attrs.each { |field, value| checked_text(value, field) }
      query = URI.parse(attrs["url"].to_s).query.to_s
      found = URI.decode_www_form(query).find { |name, value| value.present? && name.match?(CREDENTIAL_QUERY) }
      raise AuthoringDoor::InvalidInput, "url can't carry a credential (found #{Authoring::ToolText.line(found.first, max: 40)}); a person adds it in Connectors, MCP servers" if found
    rescue URI::InvalidURIError, ArgumentError
      nil
    end

    def secret_lines(server)
      server.secret_destinations.map do |line|
        { config_item: Authoring::ToolText.line(line[:config_item], max: 80), goes_to: Authoring::ToolText.line(line[:goes_to], max: 120) }
      end
    end
  end
end
