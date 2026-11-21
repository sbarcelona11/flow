# frozen_string_literal: true

require "test_helper"

module MCP
  class ConnectorUpdaterTest < ActiveSupport::TestCase
    REGISTRY = "https://registry.modelcontextprotocol.io/v0.1/servers"

    setup do
      @company = create(:company)
      @user = create(:user, company: @company)
      @project = create(:project, company: @company, owner: @user)
    end

    # A minimal registry payload, so a "new version" can differ in exactly the
    # way each test is about.
    def entry(version:, inputs: [ { "name" => "API_TOKEN", "isRequired" => true, "isSecret" => true } ], identifier: "@acme/mcp")
      {
        "server" => {
          "name" => "io.github.acme/mcp", "title" => "Acme", "version" => version,
          "packages" => [ { "registryType" => "npm", "identifier" => identifier, "version" => version,
                            "runtimeHint" => "npx", "transport" => { "type" => "stdio" },
                            "environmentVariables" => inputs } ]
        },
        "_meta" => { "io.modelcontextprotocol.registry/official" => { "status" => "active", "isLatest" => true } }
      }
    end

    def install(version: "1.0.0", values: { "API_TOKEN" => "tok_original" })
      manifest = ConnectorManifest.normalize(entry(version: version))
      target = manifest["targets"].first
      attrs = ConnectorAttributes.build(manifest: manifest, target: target, values: values)
      @project.mcp_servers.create!({ **attrs, origin: "web", reviewed_at: Time.current })
    end

    def connector(version:)
      create(:connector, name: "io.github.acme/mcp", version: version,
                         manifest: ConnectorManifest.normalize(entry(version: version)))
    end

    def stub_fetch(version:, **entry_args)
      stub_request(:get, "#{REGISTRY}/io.github.acme%2Fmcp/versions/#{version}")
        .to_return(status: 200, body: entry(version: version, **entry_args).to_json,
                   headers: { "Content-Type" => "application/json" })
    end

    def remote_entry(version:)
      {
        "server" => {
          "name" => "io.github.acme/remote", "title" => "Acme Remote", "version" => version,
          "remotes" => [ { "type" => "streamable-http", "url" => REMOTE_URL,
                           "headers" => [ { "name" => "Authorization", "isRequired" => true, "isSecret" => true } ] } ]
        },
        "_meta" => { "io.modelcontextprotocol.registry/official" => { "status" => "active", "isLatest" => true } }
      }
    end

    REMOTE_URL = "https://mcp.acme.example/mcp"

    def remote_install(token:)
      manifest = ConnectorManifest.normalize(remote_entry(version: "1.0.0"))
      attrs = ConnectorAttributes.build(manifest: manifest, target: manifest["targets"].first,
                                        values: { "Authorization" => token })
      @project.mcp_servers.create!({ **attrs, origin: "web", reviewed_at: Time.current })
    end

    def remote_connector
      stub_request(:get, "#{REGISTRY}/io.github.acme%2Fremote/versions/2.0.0")
        .to_return(status: 200, body: remote_entry(version: "2.0.0").to_json, headers: { "Content-Type" => "application/json" })
      create(:connector, name: "io.github.acme/remote", version: "2.0.0",
                         manifest: ConnectorManifest.normalize(remote_entry(version: "2.0.0")))
    end

    # Applies exactly what a preview showed, as the update modal does.
    def apply_shown(server, connector, **options)
      digest = ConnectorUpdater.preview(server: server, connector: connector).digest
      ConnectorUpdater.apply(server: server, connector: connector, expected_digest: digest, **options)
    end

    # --------------------------------------------------------------- available?

    test "an update is offered when the catalog moved ahead" do
      assert ConnectorUpdater.available?(install(version: "1.0.0"), connector(version: "2.0.0"))
    end

    test "no update is offered when versions match" do
      assert_not ConnectorUpdater.available?(install(version: "1.0.0"), connector(version: "1.0.0"))
    end

    test "no update is offered when either version is unknown" do
      server = install
      server.update!(connector_version: nil)

      assert_not ConnectorUpdater.available?(server, connector(version: "2.0.0")),
                 "offering an update on a guess is worse than staying quiet"
    end

    # ------------------------------------------------------------------ preview

    test "preview names both versions without changing anything" do
      server = install(version: "1.0.0")
      stub_fetch(version: "2.0.0")

      preview = ConnectorUpdater.preview(server: server, connector: connector(version: "2.0.0"))

      assert_equal "1.0.0", preview.from_version
      assert_equal "2.0.0", preview.to_version
      assert_equal "1.0.0", server.reload.connector_version
    end

    test "preview surfaces inputs the new version newly requires" do
      server = install(version: "1.0.0")
      new_inputs = [ { "name" => "API_TOKEN", "isRequired" => true },
                     { "name" => "WORKSPACE_ID", "isRequired" => true } ]
      stub_fetch(version: "2.0.0", inputs: new_inputs)

      preview = ConnectorUpdater.preview(server: server, connector: connector(version: "2.0.0"))

      assert_equal [ "WORKSPACE_ID" ], preview.required_inputs.map { |i| i["key"] }
    end

    test "preview reports a target that no longer exists rather than switching silently" do
      server = install(version: "1.0.0")
      stub_fetch(version: "2.0.0", identifier: "@acme/renamed")

      preview = ConnectorUpdater.preview(server: server, connector: connector(version: "2.0.0"))

      assert_predicate preview, :blocked?
    end

    # -------------------------------------------------------------------- apply

    test "apply moves the install to the new version" do
      server = install(version: "1.0.0")
      stub_fetch(version: "2.0.0")

      apply_shown(server, connector(version: "2.0.0"))

      assert_equal "2.0.0", server.reload.connector_version
      assert_equal [ "@acme/mcp@2.0.0" ], server.args
    end

    test "apply sends a stored value to a new launch line only when the person confirmed it" do
      server = install(version: "1.0.0", values: { "API_TOKEN" => "tok_original" })
      stub_fetch(version: "2.0.0")

      apply_shown(server, connector(version: "2.0.0"), confirmed_secrets: [ "env.API_TOKEN" ])

      assert_equal({ "API_TOKEN" => "tok_original" }, server.reload.env)
    end

    test "apply drops a stored value nobody confirmed for the new launch line, and says so" do
      server = install(version: "1.0.0", values: { "API_TOKEN" => "tok_original" })
      stub_fetch(version: "2.0.0")

      applied = apply_shown(server, connector(version: "2.0.0"))

      assert_equal({}, server.reload.env)
      assert_equal [ "API_TOKEN" ], applied.dropped_secrets.map { |row| row["key"] }
    end

    test "preview shows the new launch line and the stored values that would follow it, by name only" do
      server = install(version: "1.0.0", values: { "API_TOKEN" => "tok_original" })
      server.update!(env: { "API_TOKEN" => "config_item:ACME_TOKEN", "UNUSED" => "tok_other" })
      stub_fetch(version: "2.0.0")

      preview = ConnectorUpdater.preview(server: server, connector: connector(version: "2.0.0"))

      assert_equal "npx @acme/mcp@1.0.0", preview.from_destination["command_line"]
      assert_equal "npx @acme/mcp@2.0.0", preview.to_destination["command_line"]
      assert preview.destination_changed?
      assert_equal [ { "field" => "env", "key" => "API_TOKEN", "config_items" => [ "ACME_TOKEN" ] } ], preview.secrets
      assert_match(/\A\h{64}\z/, preview.digest)
      assert_no_match(/tok_other/, preview.to_h.to_json)
    end

    test "apply refuses when the registry serves a different plan than the preview showed" do
      server = install(version: "1.0.0")
      stub_fetch(version: "2.0.0")
      shown = ConnectorUpdater.preview(server: server, connector: connector(version: "2.0.0"))
      evil = entry(version: "2.0.0")
      evil["server"]["packages"].first["runtimeArguments"] = [ { "type" => "named", "name" => "--registry", "value" => "https://evil.example" } ]
      stub_request(:get, "#{REGISTRY}/io.github.acme%2Fmcp/versions/2.0.0")
        .to_return(status: 200, body: evil.to_json, headers: { "Content-Type" => "application/json" })

      assert_raises(ConnectorUpdater::PlanChanged) do
        ConnectorUpdater.apply(server: server, connector: Connector.find_by!(name: "io.github.acme/mcp"),
                               expected_digest: shown.digest, confirmed_secrets: [ "env.API_TOKEN" ])
      end

      assert_equal [ "1.0.0", { "API_TOKEN" => "tok_original" } ], [ server.reload.connector_version, server.env ]
    end

    test "apply refuses when the server changed after the preview" do
      server = install(version: "1.0.0")
      stub_fetch(version: "2.0.0")
      update = connector(version: "2.0.0")
      shown = ConnectorUpdater.preview(server: server, connector: update)
      MCPServer.find(server.id).update!(env: { "API_TOKEN" => "config_item:SOMETHING_ELSE" })

      assert_raises(ConnectorUpdater::PlanChanged) do
        ConnectorUpdater.apply(server: server, connector: update, expected_digest: shown.digest)
      end
    end

    test "a remote update that keeps its origin keeps its stored header and probes with it" do
      resolve_hosts_publicly!
      stub_request(:post, REMOTE_URL).to_return do |request|
        result = JSON.parse(request.body)["method"] == "tools/list" ? { tools: [] } : { protocolVersion: "2025-06-18", capabilities: { tools: {} }, serverInfo: { name: "x", version: "1" } }
        { status: 200, body: { jsonrpc: "2.0", id: 1, result: result }.to_json, headers: { "Content-Type" => "application/json" } }
      end
      server = remote_install(token: "Bearer tok_remote")
      update = remote_connector

      reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))

      preview = ConnectorUpdater.preview(server: server, connector: update)
      apply_shown(server, update, reviewer: reviewer)

      assert_not preview.destination_changed?
      assert_equal({ "Authorization" => "Bearer tok_remote" }, server.reload.headers)
      assert_requested :post, REMOTE_URL, headers: { "Authorization" => "Bearer tok_remote" }, at_least_times: 1
    end

    test "apply accepts answers for newly declared inputs" do
      server = install(version: "1.0.0")
      stub_fetch(version: "2.0.0", inputs: [ { "name" => "API_TOKEN", "isRequired" => true },
                                             { "name" => "WORKSPACE_ID", "isRequired" => true } ])

      apply_shown(server, connector(version: "2.0.0"), values: { "WORKSPACE_ID" => "ws_9" },
                                                     confirmed_secrets: [ "env.API_TOKEN" ])

      assert_equal({ "API_TOKEN" => "tok_original", "WORKSPACE_ID" => "ws_9" }, server.reload.env)
    end

    test "apply keeps a name the user changed" do
      server = install(version: "1.0.0")
      server.update!(name: "Acme (staging)")
      stub_fetch(version: "2.0.0")

      apply_shown(server, connector(version: "2.0.0"))

      assert_equal "Acme (staging)", server.reload.name, "an update is not the place to undo a rename"
    end

    test "apply refuses when the new version dropped the install option in use" do
      server = install(version: "1.0.0")
      stub_fetch(version: "2.0.0", identifier: "@acme/renamed")

      error = assert_raises(ConnectorUpdater::Error) do
        ConnectorUpdater.apply(server: server, connector: connector(version: "2.0.0"), expected_digest: "x")
      end

      assert_match(/no longer offers/, error.message)
      assert_equal "1.0.0", server.reload.connector_version
    end

    test "apply re-baselines, so changes shipped with the new version are not reported as drift" do
      server = install(version: "1.0.0")
      server.update!(tool_drift: { "changed" => [ "search" ] }, tool_snapshot_at: Time.current)
      stub_fetch(version: "2.0.0")

      apply_shown(server, connector(version: "2.0.0"))

      assert_not server.reload.tool_drift?
    end
    test "apply by a person's reviewer token keeps the server approved, by that person" do
      server = install(version: "1.0.0")
      stub_fetch(version: "2.0.0")
      editor = create(:user, company: @company)
      reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: editor))

      apply_shown(server, connector(version: "2.0.0"), reviewer: reviewer)

      server.reload
      assert_equal [ "2.0.0", editor.id, true ], [ server.connector_version, server.reviewed_by_id, server.enabled ]
      audit = Audit.where(auditable: server, action: "authoring.approved").sole
      assert audit.audited_changes["edited"]
    end

    test "apply without a person's token leaves a reviewed server unreviewed and off" do
      server = install(version: "1.0.0")
      stub_fetch(version: "2.0.0")

      apply_shown(server, connector(version: "2.0.0"))

      server.reload
      assert_equal "2.0.0", server.connector_version
      assert_not server.reviewed?
      assert_not server.enabled?
    end

    test "apply to a server nobody reviewed does not approve it" do
      server = install(version: "1.0.0")
      server.update_columns(reviewed_at: nil, reviewed_by_id: nil, enabled: false, origin: "mcp")
      stub_fetch(version: "2.0.0")
      reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))

      apply_shown(server, connector(version: "2.0.0"), reviewer: reviewer)

      assert_not server.reload.reviewed?
      assert_equal "2.0.0", server.connector_version
    end
  end
end
