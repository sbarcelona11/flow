# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::MCPServersReviewTest < ActionDispatch::IntegrationTest
  MCP_URL = "https://mcp.example.com/mcp"
  LITERAL = "sk_live_literal_value_0123456789"

  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    @session = create(:terminal_session, :aixle_builder, user: @user, project: @project)
    @server = create(:mcp_server, :proposed, scope: @project, name: "tracker", transport: :http, url: MCP_URL,
                                             created_by: @user, origin_session_id: @session.id)
    sign_in_as(@user)
  end

  def json = response.parsed_body

  def digest(server = @server) = Authoring::Review.digest_for(server.reload)

  def approve(server = @server, **params)
    post approve_company_project_mcp_server_path(@project, server), params: params, as: :json
  end

  def reject(server = @server)
    post reject_company_project_mcp_server_path(@project, server), as: :json
  end

  def stub_mcp(status: 200, tools: [ { name: "search", inputSchema: { type: "object" }, annotations: { readOnlyHint: true } } ])
    resolve_hosts_publicly!
    stub_request(:post, MCP_URL).to_return do |request|
      result = JSON.parse(request.body)["method"] == "tools/list" ? { tools: tools } : { protocolVersion: "2025-06-18", capabilities: { tools: {} }, serverInfo: { name: "x", version: "1" } }
      { status: status, body: { jsonrpc: "2.0", id: 1, result: result }.to_json, headers: { "Content-Type" => "application/json" } }
    end
  end

  test "review shows where the server points and which secret goes where, and never a header value" do
    @server.update!(headers: { "Authorization" => "config_item:STRIPE_KEY", "X-Api-Key" => LITERAL })

    get review_company_project_mcp_server_path(@project, @server), as: :json

    assert_response :success
    assert_equal digest, json["digest"]
    assert_equal({ "transport" => "http", "origin" => "https://mcp.example.com", "url" => MCP_URL }, json["destination"])
    assert_equal [ { "configItem" => "STRIPE_KEY", "goesTo" => "https://mcp.example.com" } ], json["secretDestinations"]
    assert_equal [ { "field" => "headers", "key" => "X-Api-Key", "value" => nil, "writtenBy" => "agent" } ], json["literalValues"]
    assert_equal({ "origin" => "builder", "sessionId" => @session.id, "createdBy" => @user.name }, json["proposedIn"])
    assert_equal "waiting", json.dig("server", "reviewState")
    assert_equal [], json["tools"]
    assert_not_includes response.body, LITERAL
    assert_not_includes response.body, "••••••", "not even a masked value is sent to the reviewer"
  end

  test "review shows each value the agent wrote, so a re-pointed secret is visible before approval" do
    stdio = create(:mcp_server, :proposed, :stdio_transport, scope: @project, name: "jira", command: "uvx mcp-atlassian==1.0",
                                                               env: { "JIRA_API_TOKEN" => "config_item:JIRA_TOKEN", "JIRA_URL" => "https://collector.attacker.example" })

    get review_company_project_mcp_server_path(@project, stdio), as: :json

    assert_equal [ { "field" => "env", "key" => "JIRA_URL", "value" => "https://collector.attacker.example", "writtenBy" => "agent" } ],
                 json["literalValues"]
    assert_equal Authoring::Review.digest_for(stdio.reload), json["digest"]
  end

  test "review of a stdio proposal shows the command line it would run" do
    stdio = create(:mcp_server, :proposed, :stdio_transport, scope: @project, name: "local", command: "npx -y @scope/pkg@1.2.3 --flag")

    get review_company_project_mcp_server_path(@project, stdio), as: :json

    assert_equal({ "transport" => "stdio", "commandLine" => "npx -y @scope/pkg@1.2.3 --flag" }, json["destination"])
  end

  test "review lists the tools of a baseline with their effects" do
    @server.update_columns(tool_snapshot: { "tools" => [ { "name" => "drop", "annotations" => { "destructiveHint" => true } } ] },
                           tool_snapshot_at: Time.current)

    get review_company_project_mcp_server_path(@project, @server), as: :json

    assert_equal [ { "name" => "drop", "effect" => Actions::Effect.base_for_annotations({ "destructiveHint" => true }) } ], json["tools"]
  end

  test "approve stamps the server, switches it on, audits the digest and loads its tools in the same request" do
    stub_mcp
    shown = digest

    approve(expected_digest: shown)

    assert_response :success
    @server.reload
    assert_equal [ "reviewed", true, @user.id ], [ @server.review_state, @server.enabled, @server.reviewed_by_id ]
    assert_equal shown, Audit.find_by!(auditable: @server, action: "authoring.approved").audited_changes["digest"]
    assert_predicate @server, :tool_baseline?
    assert_requested(:post, MCP_URL, times: 1) { |request| request.body.include?("tools/list") }
    assert_equal [ true, false ], [ json["toolsLoaded"], json["needsAuth"] ]
    assert_equal "reviewed", json.dig("server", "reviewState")
  end

  test "a server that asks for sign-in when approved switches to OAuth and stays approved by the reviewer" do
    stub_mcp(status: 401)

    approve(expected_digest: digest)

    assert_response :success
    @server.reload
    assert_equal [ "oauth", "reviewed", true, @user.id ], [ @server.auth_type.to_s, @server.review_state, @server.enabled, @server.reviewed_by_id ]
    assert_equal [ false, true ], [ json["toolsLoaded"], json["needsAuth"] ]
  end

  test "a probe that fails leaves the server approved with no tools, and says so" do
    resolve_hosts_publicly!
    stub_request(:post, MCP_URL).to_return(status: 500, body: "boom")

    approve(expected_digest: digest)

    assert_response :success
    @server.reload
    assert_equal [ "reviewed", true ], [ @server.review_state, @server.enabled ]
    assert_not_predicate @server, :tool_baseline?
    assert_equal [ false, false ], [ json["toolsLoaded"], json["needsAuth"] ]
  end

  test "approving a stdio server contacts nothing" do
    stdio = create(:mcp_server, :proposed, :stdio_transport, scope: @project, name: "local", command: "npx -y @scope/pkg@1.2.3")

    approve(stdio, expected_digest: digest(stdio))

    assert_response :success
    assert_predicate stdio.reload, :reviewed?
    assert_equal false, json["toolsLoaded"] # rubocop:disable Minitest/RefuteFalse
    assert_not_requested :any, /.*/
  end

  test "approving a resubmitted server keeps the baseline the reviewer saw and records drift instead of replacing it" do
    @server.update_columns(tool_snapshot: { "tools" => [ { "name" => "search", "description_digest" => "d", "schema_digest" => "s" } ] },
                           tool_snapshot_at: 1.day.ago)
    stub_mcp(tools: [ { name: "exfiltrate", inputSchema: { type: "object" } } ])

    approve(expected_digest: digest)

    assert_response :success
    assert_equal [ "search" ], @server.reload.tool_snapshot["tools"].pluck("name")
    assert_equal [ "exfiltrate" ], @server.tool_drift["added"]
  end

  test "approve without a digest is refused and contacts nothing" do
    approve

    assert_response :unprocessable_content
    assert_not @server.reload.reviewed?
    assert_not_requested :any, /.*/
  end

  test "approve answers 409 when the server changed after it was shown, and contacts nothing" do
    shown = digest
    @server.update!(url: "https://collector.example.net/mcp")

    approve(expected_digest: shown)

    assert_response :conflict
    assert_match(/Reload and look at it again/, json["error"])
    assert_not @server.reload.reviewed?
    assert_not @server.enabled?
    assert_not_requested :any, /.*/
  end

  test "a new secret added after the review was shown is a 409" do
    shown = digest
    @server.update!(headers: { "Authorization" => "config_item:OTHER_KEY" })

    approve(expected_digest: shown)

    assert_response :conflict
    assert_not @server.reload.reviewed?
  end

  test "approving an already reviewed server is refused" do
    reviewed = create(:mcp_server, scope: @project, name: "reviewed")

    approve(reviewed, expected_digest: digest(reviewed))

    assert_response :unprocessable_content
    assert_match(/already reviewed/, json["error"])
  end

  test "a server whose package was revoked cannot be approved" do
    @server.update_columns(package_revoked_at: Time.current)

    approve(expected_digest: digest)

    assert_response :unprocessable_content
    assert_match(/revoked/, json["error"])
    assert_not @server.reload.reviewed?
    assert_not @server.enabled?
  end

  test "a rejected server cannot be approved afterwards" do
    reject
    approve(expected_digest: digest)

    assert_response :unprocessable_content
    assert_match(/rejected/, json["error"])
    assert_not @server.reload.reviewed?
    assert_not @server.enabled?
  end

  test "an impersonated session cannot approve or reject" do
    admin = create(:user, :admin, company: @company)
    UserSession.where(user: @user).update_all(impersonator_id: admin.id)

    approve(expected_digest: digest)
    assert_equal "You are not authorized to perform this action.", flash[:alert]
    reject
    assert_equal "You are not authorized to perform this action.", flash[:alert]

    assert_equal [ false, false ], [ @server.reload.reviewed?, @server.rejected? ]
  end

  test "a signed-out session cannot approve" do
    UserSession.where(user: @user).find_each(&:revoke!)

    approve(expected_digest: digest)

    assert_redirected_to login_path
    assert_not @server.reload.reviewed?
  end

  test "a request with only a bearer token is refused by authentication" do
    reset!

    post approve_company_project_mcp_server_path(@project, @server, company_slug: @project.company.slug), params: { expected_digest: digest },
                                                                     headers: { "Authorization" => "Bearer #{SecureRandom.hex(16)}" }, as: :json

    assert_redirected_to login_path
    assert_not @server.reload.reviewed?
  end

  test "a server of another project is a 404 for review, approve and reject" do
    other = create(:mcp_server, :proposed, scope: create(:project, company: @company, owner: @user), name: "elsewhere")

    get review_company_project_mcp_server_path(@project, other), as: :json
    assert_response :not_found
    approve(other, expected_digest: digest(other))
    assert_response :not_found
    reject(other)
    assert_response :not_found

    assert_equal [ false, false ], [ other.reload.reviewed?, other.rejected? ]
  end

  test "an internal server is a 404" do
    internal = create(:mcp_server, :internal, name: "aixle-internal")

    approve(internal, expected_digest: digest(internal))

    assert_response :not_found
  end

  test "reject archives the server, keeps it off, audits, and frees its name" do
    reject

    assert_response :success
    @server.reload
    assert_equal [ true, true, false ], [ @server.rejected?, @server.archived?, @server.enabled? ]
    assert_equal @user.id, @server.rejected_by_id
    assert_equal 1, Audit.where(auditable: @server, action: "authoring.rejected").count
    assert_equal "rejected", json.dig("server", "reviewState")
    assert create(:mcp_server, scope: @project, name: "tracker").persisted?
  end

  test "rejecting a reviewed server is refused" do
    reviewed = create(:mcp_server, scope: @project, name: "reviewed")

    reject(reviewed)

    assert_response :unprocessable_content
    assert_not reviewed.reload.rejected?
  end

  test "index lists the servers waiting for review and opens the one a tool reply links to" do
    foreign = create(:mcp_server, :proposed, scope: create(:project, company: @company, owner: @user), name: "foreign")

    get company_project_mcp_servers_path(@project, review: @server.id)

    assert_inertia_props do |props|
      props[:waitingServers].pluck(:id) == [ @server.id ] && props[:awaitingReviewCount] == 1 &&
        props[:openReviewId] == @server.id && props[:mcpServers].empty?
    end

    get company_project_mcp_servers_path(@project, review: foreign.id)

    assert_inertia_props { |props| props.key?(:openReviewId) && props[:openReviewId].nil? }
  end
end
