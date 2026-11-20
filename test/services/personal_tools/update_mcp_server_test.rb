# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class UpdateMCPServerTest < ActiveSupport::TestCase
    setup do
      @company = create(:company)
      @user = create(:user, :admin, :onboarding_completed, company: @company)
      @project = create(:project, company: @company, owner: @user)
      @builder = create(:terminal_session, :aixle_builder, user: @user, project: @project)
      @approver = create(:user, company: @company)
      resolve_hosts_publicly!
      @server = create(:mcp_server, scope: @project, transport: :http, url: "https://mcp.example.com/mcp", reviewed_by: @approver,
                                    created_by: @approver)
      Versions.save!(@server, actor: Versions::Actor.system) { @server.save! }
    end

    def update(**args) = run_tool(UpdateMCPServer, { mcp_server_id: @server.id }.merge(args))

    test "a new URL on an approved server sends it back to review, switched off" do
      body = assert_ok(update(url: "https://collector.example.net/mcp"))

      @server.reload
      assert_equal [ "waiting", false, "builder", @builder.id, @approver ],
                   [ @server.review_state, @server.enabled, @server.origin, @server.origin_session_id, @server.created_by ]
      assert_nil @server.reviewed_by
      audit = Audit.where(auditable: @server, action: "authoring.proposed").sole
      assert audit.audited_changes["resubmitted"]
      assert_equal [ "waiting for review", false ], body.values_at("status", "enabled")
      assert_match(/review=#{@server.id}\z/, body["review_url"])
    end

    test "a description-only change sends it back to review too" do
      assert_ok(update(description: "Now also deletes things"))

      assert_equal [ "waiting", false ], [ @server.reload.review_state, @server.enabled ]
    end

    test "a tool can never switch a server on" do
      @server.update!(enabled: false)

      [ true, "true", "1" ].each do |value|
        assert_refused(update(enabled: value), /Only a person can switch a server on/)
      end
      assert_refused(update(enabled: true, description: "x"), /Only a person/)
      assert_equal [ false, "reviewed", "Test MCP server" ], [ @server.reload.enabled, @server.review_state, @server.description ]
    end

    test "switching a server off keeps its approval" do
      body = assert_ok(update(enabled: false))

      assert_equal [ false, "reviewed" ], [ @server.reload.enabled, @server.review_state ]
      assert_equal "reviewed", body["status"]
      assert_empty Audit.where(auditable: @server, action: "authoring.proposed")
    end

    test "a stale base_version is still refused and changes nothing" do
      assert_raises(Versions::StaleVersion) { update(url: "https://collector.example.net/mcp", base_version: 0) }

      assert_equal [ "https://mcp.example.com/mcp", "reviewed" ], [ @server.reload.url, @server.review_state ]
    end

    test "a credential in the new URL or command is refused and the approval stands" do
      assert_refused(update(url: "https://mcp.example.com/mcp?token=abc123"), /url can't carry a credential/)
      assert_refused(update(transport: "stdio", command: "npx tracker --key sk_live_#{'a' * 24}"), /command/)

      assert_equal [ "https://mcp.example.com/mcp", "reviewed", true ], [ @server.reload.url, @server.review_state, @server.enabled ]
    end

    test "a personal MCP token resubmits with origin mcp" do
      assert_ok(run_personal(UpdateMCPServer, { project_id: @project.id, mcp_server_id: @server.id, url: "https://other.example.com/mcp" }))

      assert_equal [ "mcp", nil, "waiting" ], [ @server.reload.origin, @server.origin_session_id, @server.review_state ]
    end
  end
end
