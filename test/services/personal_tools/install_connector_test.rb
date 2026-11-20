# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class InstallConnectorTest < ActiveSupport::TestCase
    MCP_URL = "https://mcp.tracker.example.com/mcp"

    setup do
      @company = create(:company)
      @user = create(:user, :admin, :onboarding_completed, company: @company)
      @project = create(:project, company: @company, owner: @user)
      @builder = create(:terminal_session, :aixle_builder, user: @user, project: @project)
      create(:config_item, scope: @project, name: "TRACKER_TOKEN", item_type: :secret, value: "very-secret-value-0123456789")
      resolve_hosts_publicly!
      stub_request(:post, MCP_URL)
    end

    def connector_with(inputs, url: MCP_URL)
      connector = create(:connector, name: "com.acme/tracker")
      target = { "id" => "remote-http", "kind" => "remote", "transport" => "http", "url" => url, "supported" => true, "inputs" => inputs }
      connector.update!(manifest: connector.manifest.merge("targets" => [ target ]))
      # The registry adapter, not the installer: the manifest is re-fetched at install time through this seam.
      MCP::ConnectorRegistryClient.stubs(:fetch).returns(connector.manifest)
      connector
    end

    def secret_header = { "key" => "Authorization", "kind" => "header", "secret" => true, "required" => true }

    def install(connector, values) = run_tool(InstallConnector, { connector_name: connector.name, values: values })

    test "the install is a disabled proposal that nothing contacts, and says where the secret goes" do
      connector = connector_with([ secret_header ])

      body = assert_ok(install(connector, "Authorization" => "Bearer config_item:TRACKER_TOKEN"))

      server = MCPServer.find(body["id"])
      assert_equal [ "builder", @builder.id, @user, "waiting", false ],
                   [ server.origin, server.origin_session_id, server.created_by, server.review_state, server.enabled ]
      assert_equal 1, Audit.where(auditable: server, action: "authoring.proposed").count
      assert_not_requested :post, MCP_URL
      assert_nil server.tool_snapshot_at
      assert_equal [ "waiting for review", false ], body.values_at("status", "enabled")
      assert_equal [ { "config_item" => "TRACKER_TOKEN", "goes_to" => "https://mcp.tracker.example.com" } ], body["secret_goes_to"]
      assert_not body.key?("needs_auth")
      assert_not_includes body.to_json, "very-secret-value"
    end

    test "a personal MCP token proposes with origin mcp" do
      connector = connector_with([])

      body = assert_ok(run_personal(InstallConnector, { project_id: @project.id, connector_name: connector.name }))

      assert_equal [ "mcp", nil, false ], MCPServer.find(body["id"]).then { |s| [ s.origin, s.origin_session_id, s.enabled ] }
    end

    test "a secret input written as a value, or naming a missing Config Item, is refused and nothing is created" do
      connector = connector_with([ secret_header ])

      [ "sk_live_#{'a' * 24}", "plain-looking-value", "config_item:MISSING" ].each do |value|
        assert_no_difference -> { @project.mcp_servers.count } do
          assert_refused(install(connector, "Authorization" => value), /Config Item/)
        end
      end
    end

    test "an input named like a credential is a secret even when the manifest forgets to say so" do
      connector = connector_with([ { "key" => "X-Api-Key", "kind" => "header", "required" => true },
                                   { "key" => "TRACKER_PASSWORD", "kind" => "env" } ])

      assert_refused(install(connector, "X-Api-Key" => "3f9a7c21d4e8b6a0"), /X-Api-Key is a secret/)
      assert_empty @project.mcp_servers
    end

    test "a secret template variable must name a Config Item" do
      connector = connector_with([ { "key" => "Authorization", "kind" => "header", "value_template" => "Bearer {token}",
                                     "variables" => { "token" => { "isSecret" => true } } } ])

      assert_refused(install(connector, "token" => "3f9a7c21d4e8b6a0"), /token is a secret/)
      body = assert_ok(install(connector, "token" => "config_item:TRACKER_TOKEN"))
      assert_equal({ "Authorization" => "Bearer config_item:TRACKER_TOKEN" }, MCPServer.find(body["id"]).headers)
    end

    test "a plain input carrying a credential value or a missing Config Item is refused" do
      connector = connector_with([ { "key" => "X-Workspace", "kind" => "header" } ])

      assert_refused(install(connector, "X-Workspace" => "Bearer abcdef0123456789abcdef"), /credential/)
      assert_refused(install(connector, "X-Workspace" => "config_item:NOPE"), /NOPE, which does not exist/)
      assert_empty @project.mcp_servers
    end
  end
end
