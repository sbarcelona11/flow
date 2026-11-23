# frozen_string_literal: true

class Web::Company::Projects::MCPServersController < Web::Company::Projects::ApplicationController
  rate_limit to: 30, within: 1.minute, only: %i[approve reject update_connector], by: -> { current_user.id },
             with: -> { render json: { error: "Too many reviews. Try again in a minute." }, status: :too_many_requests }
  rate_limit to: 60, within: 1.minute, only: %i[review connector_update], by: -> { current_user.id },
             with: -> { render json: { error: "Too many requests. Try again in a minute." }, status: :too_many_requests }

  class BadRequest < StandardError; end

  rescue_from BadRequest, Authoring::Review::AlreadyReviewed, Authoring::Review::Rejected, Authoring::Review::Archived,
              Authoring::Review::Revoked do |error|
    render json: { error: error.message }, status: :unprocessable_content
  end
  rescue_from Authoring::Review::ContentChanged do |error|
    render json: { error: "#{error.message}. Reload and look at it again before approving." }, status: :conflict
  end

  def index
    # includes(oauth_credentials: :oauth_client): MCPServerResource#oauth_status
    # reads the loaded association in memory — and asks each credential whether it
    # is refreshable, which touches its oauth_client — so the status column is not
    # an N+1 across the list. :manual_oauth_client for the same reason — the form
    # needs to know whether one is configured, on every row.
    servers = MCPServer.visible_for_project(current_project)
                       .includes({ oauth_credentials: :oauth_client }, :manual_oauth_client)
                       .order(kind: :asc, created_at: :desc)
    config_items = ConfigItem.visible_for_project(current_project).pluck(:name)
    archived = MCPServer.for_project(current_project).archived.order(archived_at: :desc)
    waiting = MCPServer.for_project(current_project).unarchived.awaiting_review.order(created_at: :desc).to_a

    render inertia: "Projects/McpServers/McpServersPage", props: {
      archived_servers: archived.map { |s| MCPServerResource.new(s, params: { user: current_user }).to_h },
      waiting_servers: waiting.map { |s| MCPServerResource.new(s, params: { user: current_user }).to_h },
      awaiting_review_count: waiting.size,
      open_review_id: waiting.find { |s| s.id.to_s == params[:review].to_s }&.id,
      project: project_props,
      # params[:user] lets oauth_status resolve the CURRENT viewer's credential for
      # per_user servers (otherwise every per_user server reads "Not connected").
      mcp_servers: servers.map { |s|
        MCPServerResource.new(s, params: {
          user: current_user,
          connector_statuses: catalog_index(servers).transform_values(&:first),
          connector_versions: catalog_index(servers).transform_values(&:last)
        }).to_h
      },
      config_item_names: config_items,
      # The connector catalog is a second way to add an MCP server, not a
      # separate resource, so it is served with this page and browsed from it.
      # Searching partial-reloads only these two props.
      connectors: catalog_connectors.map { |c| ConnectorResource.new(c).to_h },
      connector_query: connector_query,
      catalog_synced_at: Connector.maximum(:updated_at)
    }
  end

  def create
    server = current_project.mcp_servers.new
    assign_server_params(server)
    Authoring::Review.stamp_web!(server, current_user, user_session: current_user_session)
    Versions.save!(server, actor: version_actor) { server.save! }
    sync_manual_oauth_client(server)
    redirect_to company_project_mcp_servers_path(current_project), notice: "MCP server created"
  rescue ActiveRecord::RecordInvalid
    redirect_to company_project_mcp_servers_path(current_project), inertia: { errors: server.errors }
  end

  def update
    server = current_project.mcp_servers.unarchived.find(params[:id])
    moved = false
    Versions.save!(server, actor: version_actor, base_version: params[:base_version]) do
      assign_server_params(server)
      moved = server.destination_changed?
      save_edit!(server)
    end
    sync_manual_oauth_client(server)
    notice = moved ? "MCP server updated. Its address changed, so its stored header and env values and its OAuth connections were cleared — enter them again." : "MCP server updated"
    redirect_to company_project_mcp_servers_path(current_project), notice: notice
  rescue ActiveRecord::RecordInvalid
    redirect_to company_project_mcp_servers_path(current_project), inertia: { errors: server.errors }
  end

  def destroy
    server = current_project.mcp_servers.unarchived.find(params[:id])
    Versions.archive!(server, actor: version_actor)
    redirect_to company_project_mcp_servers_path(current_project), notice: "MCP server archived"
  end

  # Moves an install to the version the catalog now carries. Explicit on purpose:
  # updating changes which code runs, which is exactly what pinning a version
  # exists to prevent happening quietly.
  def connector_update
    server = current_project.mcp_servers.unarchived.find(params[:id])
    render json: connector_update_payload(MCP::ConnectorUpdater.preview(server: server, connector: catalog_connector!(server)))
  end

  def update_connector
    server = current_project.mcp_servers.unarchived.find(params[:id])
    digest = params[:expected_digest].to_s
    raise BadRequest, "Send the digest of the update you were shown." if digest.blank?

    applied = MCP::ConnectorUpdater.apply(
      server: server, connector: catalog_connector!(server), expected_digest: digest,
      confirmed_secrets: Array(params[:confirmed_secrets]).grep(String), values: install_values, actor: version_actor,
      reviewer: Authoring::Review.web_reviewer(user_session: current_user_session)
    )
    render json: { name: server.name, version: server.connector_version,
                   droppedSecrets: applied.dropped_secrets.map { |row| connector_secret(row) } }
  rescue MCP::ConnectorUpdater::PlanChanged => e
    render json: { error: e.message }, status: :conflict
  rescue MCP::ConnectorUpdater::Error, ActiveRecord::RecordInvalid => e
    render json: { error: e.message }, status: :unprocessable_content
  end

  def accept_tool_drift
    server = current_project.mcp_servers.find(params[:id])
    outcome = MCP::ToolDriftDetector.accept(server)

    notice = outcome.status == :ok ? "Tool changes accepted for #{server.name}" : nil
    alert = notice ? nil : "Could not re-check #{server.name} (#{outcome.status}). Nothing was accepted."

    redirect_to company_project_mcp_servers_path(current_project), notice: notice, alert: alert
  end

  def refresh_tools
    server = current_project.mcp_servers.find(params[:id])
    return redirect_back_with(alert: NOT_REVIEWED_ALERT) unless server.contactable?

    token = Oauth::TokenService.access_token_for(server: server, user: current_user) if server.auth_type_oauth?
    outcome = if server.tool_baseline?
      MCP::ToolDriftDetector.enrich(server, access_token: token)
    else
      MCP::ToolDriftDetector.capture(server, access_token: token)
    end

    notice, alert = refresh_tools_messages(server, outcome)
    redirect_to company_project_mcp_servers_path(current_project), notice: notice, alert: alert
  rescue Oauth::ReauthRequired
    redirect_back_with(alert: "Connect #{server.name} before loading its tools.")
  end

  def review
    render json: review_payload(reviewable_server)
  end

  # Approves the server as the reviewer saw it (`expected_digest`), then loads its tools in the same request: the
  # person is present, so the first contact happens under their approval. The approval commits before the probe, so an
  # unreachable server stays approved with no tools, as a web install does, and Refresh tools can load them later.
  def approve
    server = reviewable_server
    digest = params[:expected_digest].to_s
    raise BadRequest, "Send the digest of the version you reviewed." if digest.blank?

    Versions.save!(server, actor: version_actor) do
      Authoring::Review.approve!([ server ], user_session: current_user_session, project: current_project,
                                             expected_digests: { server => digest })
    end
    loaded = load_approved_tools(server.reload)
    render json: review_payload(server.reload).merge(loaded)
  end

  def reject
    server = reviewable_server
    Versions.save!(server, actor: version_actor) do
      Authoring::Review.reject!([ server ], user_session: current_user_session, project: current_project)
    end
    render json: review_payload(server.reload)
  end

  private

  NOT_REVIEWED_ALERT = "Approve this server before connecting it or loading its tools."

  def refresh_tools_messages(server, outcome)
    case outcome.status
    when :ok then [ "Tools loaded.", nil ]
    when :drifted
      [ nil, "This server's tools changed since they were approved. Review the change before using them in actions." ]
    when :unauthorized then [ nil, "Connect #{server.name} before loading its tools." ]
    when :unreviewed then [ nil, NOT_REVIEWED_ALERT ]
    when :unsupported then [ nil, "Tools cannot be loaded from a stdio server here." ]
    else [ nil, "Could not load tools from #{server.name}: #{outcome.error || outcome.status}." ]
    end
  end

  # Comfortably above the curated seed (32 entries) so the default view is never
  # a truncated version of it, and roomy enough that a search rarely hides a
  # match behind a limit the UI does not mention.
  CATALOG_PAGE_SIZE = 60
  SCALAR_TYPES = [ String, Numeric, TrueClass, FalseClass ].freeze

  # Answers for inputs the new version newly declares. Same coercion rule as the
  # install path: scalars and arrays of scalars only, nested structures dropped
  # at the door rather than trusted to be ignored downstream.
  def install_values
    raw = params[:values]
    return {} unless raw.respond_to?(:to_unsafe_h)

    raw.to_unsafe_h.each_with_object({}) do |(key, value), memo|
      memo[key.to_s] = value.to_s if SCALAR_TYPES.any? { |type| value.is_a?(type) }
    end
  end

  # Archived ones included, so approving a rejected server says why instead of a 404. Internal servers have no project.
  def reviewable_server
    MCPServer.for_project(current_project).find(params[:id])
  end

  def load_approved_tools(server)
    return { toolsLoaded: false, needsAuth: false } if server.transport_stdio?

    reviewer = Authoring::Review.web_reviewer(user_session: current_user_session)
    outcome, = MCP::ConnectorInstaller.load_tools!(server, actor: version_actor, reviewer: reviewer)
    loaded = outcome.status.in?(%i[ok drifted])
    { toolsLoaded: loaded, needsAuth: server.reload.auth_type_oauth? && !loaded }
  end

  # A secret value never goes out, masked or not: a secret is named by its Config Item, and a hidden value only by the
  # key that carries it. What is shown here is what MCPServer#review_content (the digest) covers.
  def review_payload(server)
    written_by = server.origin.to_s == "web" ? "person" : "agent"
    {
      server: MCPServerResource.new(server, params: { user: current_user }).to_h.except("headers", "env"),
      digest: Authoring::Review.digest_for(server),
      destination: review_destination(server),
      secretDestinations: server.secret_destinations.map { |row| { configItem: row[:config_item], goesTo: row[:goes_to] } },
      literalValues: server.review_literals.map { |row| row.symbolize_keys.merge(writtenBy: written_by) },
      tools: server.review_content["tool_effects"].map { |name, effect| { name: name, effect: effect } },
      proposedIn: { origin: server.origin, sessionId: server.origin_session_id, createdBy: server.created_by&.name }
    }
  end

  def review_destination(server)
    return { transport: "stdio", commandLine: server.command_line } if server.transport_stdio?

    { transport: server.transport.to_s, origin: MCPServer.origin_of(server.url), url: server.url }
  end

  def catalog_connector!(server)
    Connector.find_by(name: server.connector_name) || raise(BadRequest, "This connector is no longer in the catalog")
  end

  def connector_update_payload(preview)
    {
      fromVersion: preview.from_version, toVersion: preview.to_version, blocked: preview.blocked?,
      blockedReason: preview.target_missing? ? "This version no longer offers the install option you are using" : preview.blocked_reason,
      from: destination_json(preview.from_destination), to: preview.to_destination && destination_json(preview.to_destination),
      destinationChanged: preview.destination_changed?,
      secrets: preview.secrets.map { |row| connector_secret(row) },
      requiredInputs: preview.required_inputs.map { |input| input["key"] },
      digest: preview.digest
    }
  end

  def destination_json(view)
    return { transport: "stdio", commandLine: view["command_line"] } if view["transport"] == "stdio"

    { transport: view["transport"], origin: view["origin"], url: view["url"] }
  end

  def connector_secret(row)
    { id: "#{row['field']}.#{row['key']}", field: row["field"], key: row["key"], configItems: row["config_items"] }
  end

  def redirect_back_with(alert:)
    redirect_to company_project_mcp_servers_path(current_project), alert: alert
  end

  # One query for the whole list: every catalog-installed server needs its
  # connector's CURRENT status and version, and resolving those per row would be
  # an N+1 across a page of servers.
  def catalog_index(servers)
    @catalog_index ||= begin
      names = servers.filter_map(&:connector_name).uniq
      rows = names.any? ? Connector.where(name: names).pluck(:name, :status, :version) : []
      rows.to_h { |name, status, version| [ name, [ status, version ] ] }
    end
  end

  def connector_query
    params[:connector_q].to_s.strip
  end

  # Two different jobs, so two different scopes.
  #
  # SEARCH goes over the whole mirror — ~19.5k entries — because that is the
  # point of holding a local copy: the registry API can only match server-name
  # substrings, so "issue tracker" finds nothing upstream.
  #
  # The DEFAULT view shows the curated set only. The open registry is mostly
  # long tail: thousands of generated and abandoned entries whose only ranking
  # signal is how recently they were published. Opening on "everything, ordered
  # by something weak" teaches people the catalog is noise. Opening on a list
  # assembled from measured popularity teaches them it is worth searching.
  #
  # The trade is real and deliberate: everything outside the curated set is
  # reachable by search alone, never by browsing.
  def catalog_connectors
    return Connector.discoverable.search(connector_query).limit(CATALOG_PAGE_SIZE) if connector_query.present?

    Connector.discoverable.where(featured: true).popular.limit(CATALOG_PAGE_SIZE)
  end

  # The masking sentinel MCPServerResource serializes in place of every stored
  # header/env value (must match MASK in McpServerFormModal.tsx).
  SECRET_MASK = ("•" * 6).freeze

  def preserved_param_paths
    [ [ :mcpServer, :env ], [ :mcpServer, :headers ], [ :values ] ]
  end

  def server_params
    params.require(:mcp_server).permit(
      :name, :url, :transport, :description, :enabled,
      :command, :auth_type, :credential_scope, headers: {}, env: {}
    ).merge(kind: :custom)
  end

  # Destination first, so the server can tell whether its stored values still
  # apply before the submitted ones are unmasked against them.
  # A person who changes what a reviewed server points at or sends is the reviewer of that change; a server nobody has
  # reviewed stays waiting, and enabling it here fails validation.
  def save_edit!(server)
    return server.save! unless server.reviewed? && server.approved_content_changed?

    Authoring::Review.web_reviewer(user_session: current_user_session).restamp!(server) { server.save! }
  end

  def assign_server_params(server)
    permitted = server_params
    server.assign_attributes(permitted.except(:headers, :env))
    server.assign_attributes(unmasked_secrets(permitted, server))
  end

  # Credentials for an authorization server that will not let us register ourselves
  # (see MCP::RegistrationError). Only the client id and secret are hand-entered —
  # the endpoints still come from discovery on the next connect, which is why a row
  # is saved here with neither.
  #
  # Clearing the client id deletes the client, and with it (dependent: :destroy) the
  # credentials obtained through it: they were issued to that OAuth app and are worth
  # nothing without it.
  def sync_manual_oauth_client(server)
    return unless params[:mcp_server].key?(:oauth_client_id)

    client_id = params[:mcp_server][:oauth_client_id].to_s.strip
    return server.manual_oauth_client&.destroy if client_id.blank?

    client = server.manual_oauth_client || server.build_manual_oauth_client(source: OauthClient::SOURCE_MANUAL)
    client.client_id = client_id
    secret = params[:mcp_server][:oauth_client_secret].to_s
    client.client_secret = secret.presence unless secret == SECRET_MASK
    client.save!
  end

  # The UI resubmits an untouched header/env value as the masking sentinel (it
  # never sees the real secret), so each sentinel is swapped back for the stored
  # value. Keys removed in the UI are absent and stay removed; freshly entered
  # values pass through.
  #
  # Only while the server still points where the values were entered for: after
  # a change of address a sentinel resolves to nothing, so re-pointing a server
  # can never carry its credentials along to the new host.
  def unmasked_secrets(permitted, server)
    keep = server.persisted? && !server.destination_changed?

    %i[headers env].each_with_object({}) do |field, secrets|
      submitted = permitted[field]
      next if submitted.nil?

      stored = keep ? server.public_send(field) : {}
      secrets[field] = submitted.to_h.each_with_object({}) do |(key, value), memo|
        resolved = value == SECRET_MASK ? stored[key.to_s] : value
        memo[key] = resolved unless resolved.nil?
      end
    end
  end
end
