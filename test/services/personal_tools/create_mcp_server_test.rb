# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class CreateMCPServerTest < ActiveSupport::TestCase
    setup do
      @company = create(:company)
      @user = create(:user, :admin, :onboarding_completed, company: @company)
      @project = create(:project, company: @company, owner: @user)
      @builder = create(:terminal_session, :aixle_builder, user: @user, project: @project)
      resolve_hosts_publicly!
    end

    def server_params(**overrides) = { name: "tracker", url: "https://mcp.example.com/mcp", transport: "http" }.merge(overrides)

    test "the Builder's server is a disabled proposal with its origin, session and an audit row" do
      body = assert_ok(run_tool(CreateMCPServer, server_params))

      server = MCPServer.find(body["id"])
      assert_equal [ "builder", @builder.id, @user, "waiting", false ],
                   [ server.origin, server.origin_session_id, server.created_by, server.review_state, server.enabled ]
      assert_equal @user, Audit.where(auditable: server, action: "authoring.proposed").sole.user
      assert_equal [ "waiting for review", false ], body.values_at("status", "enabled")
      assert_match(/mcp_servers\?review=#{server.id}\z/, body["review_url"])
      assert_includes body["next_step"], "approve"
    end

    test "a personal MCP token proposes with origin mcp and no session, without the action-step flag" do
      body = assert_ok(run_personal(CreateMCPServer, server_params(project_id: @project.id)))

      server = MCPServer.find(body["id"])
      assert_equal [ "mcp", nil, false ], [ server.origin, server.origin_session_id, server.enabled ]
    end

    test "nothing is sent to the server it proposes" do
      stub_request(:post, "https://mcp.example.com/mcp")

      assert_ok(run_tool(CreateMCPServer, server_params))

      assert_not_requested :post, "https://mcp.example.com/mcp"
    end

    test "a credential in the URL is refused and nothing is created" do
      [ "https://mcp.example.com/mcp?key=sk_live_#{'a' * 24}", "https://mcp.example.com/mcp?api_key=3f9a7c21d4e8",
        "https://user:hunter2@mcp.example.com/mcp" ].each do |url|
        assert_no_difference -> { @project.mcp_servers.count } do
          assert_refused(run_tool(CreateMCPServer, server_params(url: url)), /url can't carry a credential/)
        end
      end
    end

    test "a credential in the command or description is refused" do
      assert_refused(run_tool(CreateMCPServer, server_params(transport: "stdio", url: nil, command: "npx -y tracker --token ghp_#{'b' * 36}")),
                     /command can't carry a credential/)
      assert_refused(run_tool(CreateMCPServer, server_params(description: "Bearer abcdef0123456789abcdef")), /description/)
      assert_empty @project.mcp_servers
    end
  end
end
