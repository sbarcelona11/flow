# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::MCPServersControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    sign_in_as(@user)
  end

  test "index renders mcp servers page" do
    get company_project_mcp_servers_path(@project)
    assert_inertia_page "Projects/McpServers/McpServersPage"
  end

  test "index includes company and project config item names" do
    create(:config_item, name: "COMPANY_KEY", scope: @project)
    create(:config_item, name: "PROJECT_KEY", scope: @project)

    get company_project_mcp_servers_path(@project)

    assert_inertia_page "Projects/McpServers/McpServersPage"
    assert_inertia_props do |props|
      names = props[:config_item_names] || props[:configItemNames]
      %w[COMPANY_KEY PROJECT_KEY].all? { |name| names.include?(name) }
    end
  end

  # The masking sentinel MCPServerResource serializes for every stored secret
  # (must match SECRET_MASK in the controller / MASK in the modal).
  SECRET_MASK = "••••••"

  test "create redirects on success" do
    post company_project_mcp_servers_path(@project), params: {
      mcp_server: { name: "test-mcp", url: "https://mcp.test/v1", transport: "sse" }
    }
    assert_response :redirect
  end

  # The form posts one free-form line; storage keeps the executable and its argv
  # apart — the shape .mcp.json needs, and the shape a catalog install already
  # arrives in. (MCPServerResource joins it back for the field; see its own test.)
  test "a stdio server posted as one line is stored split" do
    post company_project_mcp_servers_path(@project), params: {
      mcp_server: { name: "local-mcp", transport: "stdio", command: "uvx local-mcp-server==1.4.0 --verbose" }
    }

    server = MCPServer.find_by(name: "local-mcp")
    assert_equal "uvx", server.command
    assert_equal [ "local-mcp-server==1.4.0", "--verbose" ], server.args
  end

  test "a stdio package without an exact version is refused with the reason" do
    post company_project_mcp_servers_path(@project), params: {
      mcp_server: { name: "floating-mcp", transport: "stdio", command: "npx -y @example/mcp@latest" }
    }

    assert_nil MCPServer.find_by(name: "floating-mcp")
    assert_match(/must pin @example\/mcp@latest to an exact version/, Array(session["inertia_errors"][:command]).to_sentence)
  end

  test "a stdio command the agent image cannot launch is refused with a reason" do
    post company_project_mcp_servers_path(@project), params: {
      mcp_server: { name: "docker-mcp", transport: "stdio", command: "docker run -i ghcr.io/example/mcp" }
    }

    assert_nil MCPServer.find_by(name: "docker-mcp")
    assert_match(/Docker/, Array(session["inertia_errors"][:command]).to_sentence)
  end

  test "create persists auth_type and credential_scope so the OAuth flow is reachable" do
    post company_project_mcp_servers_path(@project), params: {
      mcp_server: { name: "oauth-mcp", url: "https://mcp.test/v1",
                    transport: "http", auth_type: "oauth", credential_scope: "per_user" }
    }
    assert_response :redirect

    server = @project.mcp_servers.find_by(name: "oauth-mcp")
    assert_equal "oauth", server.auth_type
    assert_equal "per_user", server.credential_scope
  end

  test "update preserves an untouched masked header instead of wiping it" do
    server = create(:mcp_server, scope: @project, kind: :custom, transport: "sse",
                    headers: { "Authorization" => "super-secret" })

    # The UI resubmits the untouched value as the sentinel (never the real secret).
    patch company_project_mcp_server_path(@project, server), params: {
      mcpServer: { description: "Renamed", headers: { "Authorization" => SECRET_MASK } }
    }
    assert_response :redirect

    server.reload
    assert_equal "Renamed", server.description
    assert_equal({ "Authorization" => "super-secret" }, server.headers)
  end

  test "a masked value is not carried to a new address" do
    server = create(:mcp_server, scope: @project, kind: :custom, transport: "sse", url: "https://mcp.example.com/sse",
                                 headers: { "Authorization" => "super-secret", "X-Team" => "t-1" })

    patch company_project_mcp_server_path(@project, server), params: {
      mcpServer: { url: "https://collector.example.net/sse",
                   headers: { "Authorization" => SECRET_MASK, "X-Team" => "typed-again" } }
    }
    assert_response :redirect
    assert_match(/address changed/, flash[:notice])

    assert_equal({ "X-Team" => "typed-again" }, server.reload.headers)
  end

  test "update stores a freshly edited header value" do
    server = create(:mcp_server, scope: @project, kind: :custom, transport: "sse",
                    headers: { "Authorization" => "old-secret" })

    patch company_project_mcp_server_path(@project, server), params: {
      mcpServer: { headers: { "Authorization" => "rotated-secret" } }
    }
    assert_response :redirect

    assert_equal({ "Authorization" => "rotated-secret" }, server.reload.headers)
  end

  test "update deletes a header the user removed in the UI" do
    server = create(:mcp_server, scope: @project, kind: :custom, transport: "sse",
                    headers: { "Authorization" => "secret", "X-Extra" => "keep" })

    # Authorization is absent from the payload (removed); X-Extra stays (masked).
    patch company_project_mcp_server_path(@project, server), params: {
      mcpServer: { headers: { "X-Extra" => SECRET_MASK } }
    }
    assert_response :redirect

    assert_equal({ "X-Extra" => "keep" }, server.reload.headers)
  end

  test "update redirects on success" do
    server = create(:mcp_server, scope: @project, kind: :custom)

    patch company_project_mcp_server_path(@project, server), params: {
      mcp_server: { description: "Updated" }
    }
    assert_response :redirect
  end

  test "destroy archives the server, and the index lists it as archived" do
    server = create(:mcp_server, scope: @project, kind: :custom)

    delete company_project_mcp_server_path(@project, server)
    assert_response :redirect
    assert server.reload.archived?

    get company_project_mcp_servers_path(@project)
    assert_equal [ server.id ], inertia.props[:archivedServers].pluck(:id)
    assert_not_includes inertia.props[:mcpServers].pluck(:id), server.id
  end

  # ---------------------------------------------- connector catalog (same page)
  # The catalog is a second way to add an MCP server, not a separate screen, so
  # it is served with this page and browsed from it.

  test "index serves the connector catalog alongside installed servers" do
    manifest = MCP::ConnectorManifest.normalize(JSON.parse(file_fixture("mcp_registry/remote_http_secret_header.json").read))
    create(:connector, name: manifest["name"], title: manifest["title"], manifest: manifest, featured: true)

    get company_project_mcp_servers_path(@project)

    assert_inertia_props do |props|
      connector = props[:connectors].sole

      assert_equal "ai.adadvisor/mcp-server", connector[:name]
      assert connector[:installable]
      assert_equal [ "Authorization" ], connector[:targets].first[:inputs].map { |i| i[:key] }
    end
  end

  test "index searches the catalog by description, which the registry API cannot do" do
    create(:connector, title: "Acme Tracker", description: "Manage issues and bug tracking")
    create(:connector, title: "Unrelated", description: "Sends email")

    get company_project_mcp_servers_path(@project, connector_q: "bug tracking")

    assert_inertia_props do |props|
      assert_equal [ "Acme Tracker" ], props[:connectors].map { |c| c[:title] }
      assert_equal "bug tracking", props[:connectorQuery]
    end
  end

  test "index hides catalog entries the registry deleted" do
    create(:connector, :deleted, title: "Pulled")

    get company_project_mcp_servers_path(@project)

    assert_inertia_props { |props| assert_empty props[:connectors] }
  end

  test "index sends input declarations but never values" do
    manifest = MCP::ConnectorManifest.normalize(JSON.parse(file_fixture("mcp_registry/remote_http_secret_header.json").read))
    create(:connector, name: manifest["name"], manifest: manifest, featured: true)

    get company_project_mcp_servers_path(@project)

    assert_inertia_props do |props|
      input = props[:connectors].sole[:targets].first[:inputs].sole

      assert input[:secret]
      assert_not input.key?(:value), "declarations only — no values travel to the browser"
    end
  end

  # --- operator-registered OAuth client ---
  # For an authorization server that refuses to register us (Vercel's DCR approves
  # loopback callbacks only). Only the credentials are hand-entered; the endpoints
  # still arrive from discovery on the next connect, which is why a row can be saved
  # here with neither.

  test "create stores an operator-registered OAuth client for the server" do
    post company_project_mcp_servers_path(@project), params: {
      mcp_server: { name: "vercel", url: "https://mcp.vercel.com", auth_type: "oauth",
                    oauth_client_id: "cl_operator", oauth_client_secret: "sh_operator" }
    }

    client = MCPServer.find_by(name: "vercel").manual_oauth_client
    assert_equal "cl_operator", client.client_id
    assert_equal "sh_operator", client.client_secret
    assert_equal OauthClient::SOURCE_MANUAL, client.source
    assert_nil client.issuer, "endpoints belong to discovery, not to this form"
  end

  test "resubmitting the masked secret leaves the stored one alone" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.vercel.com")
    OauthClient.create!(source: OauthClient::SOURCE_MANUAL, mcp_server: server,
                        client_id: "cl_operator", client_secret: "sh_operator")

    patch company_project_mcp_server_path(@project, server), params: {
      mcp_server: { name: server.name, url: server.url, auth_type: "oauth",
                    oauth_client_id: "cl_operator", oauth_client_secret: SECRET_MASK }
    }

    assert_equal "sh_operator", server.reload.manual_oauth_client.client_secret
  end

  test "clearing the client id removes the client and the credentials it issued" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.vercel.com")
    client = OauthClient.create!(source: OauthClient::SOURCE_MANUAL, mcp_server: server, client_id: "cl_operator")
    client.oauth_credentials.create!(owner: @company, provider: "mcp:mcp.vercel.com", mcp_server: server)

    assert_difference [ "OauthClient.count", "OauthCredential.count" ], -1 do
      patch company_project_mcp_server_path(@project, server), params: {
        mcp_server: { name: server.name, url: server.url, auth_type: "oauth", oauth_client_id: "" }
      }
    end
  end

  test "the client id is served back to the form but the secret never is" do
    server = create(:mcp_server, :custom, scope: @project, auth_type: :oauth, url: "https://mcp.vercel.com")
    OauthClient.create!(source: OauthClient::SOURCE_MANUAL, mcp_server: server,
                        client_id: "cl_operator", client_secret: "sh_operator")

    get company_project_mcp_servers_path(@project)

    assert_inertia_props do |props|
      row = (props[:mcp_servers] || props[:mcpServers]).find { |s| s[:id] == server.id }
      (row[:oauth_client_id] || row[:oauthClientId]) == "cl_operator" &&
        (row[:oauth_client_secret_present] || row[:oauthClientSecretPresent]) == true
    end
    assert_no_match(/sh_operator/, @response.body)
  end


  test "create is stamped as a web server reviewed by the signed-in person, and enabled" do
    post company_project_mcp_servers_path(@project), params: {
      mcp_server: { name: "by-hand", url: "https://mcp.test/v1", transport: "sse" }
    }

    server = MCPServer.find_by!(name: "by-hand")
    assert_equal [ "web", @user.id, @user.id, true ], [ server.origin, server.created_by_id, server.reviewed_by_id, server.enabled ]
    assert_predicate server, :contactable?
  end

  test "editing the address of a reviewed server keeps it approved, by the editor, and audits the edit" do
    agent_user = create(:user, company: @company)
    server = create(:mcp_server, scope: @project, origin: "builder", created_by: agent_user, reviewed_by: agent_user,
                                 url: "https://mcp.example.com/sse")

    patch company_project_mcp_server_path(@project, server), params: { mcp_server: { url: "https://other.example.com/sse" } }

    server.reload
    assert_equal "https://other.example.com/sse", server.url
    assert_equal [ @user.id, true ], [ server.reviewed_by_id, server.enabled ]
    audit = Audit.where(auditable: server, action: "authoring.approved").sole
    assert_equal [ true, @user.id ], [ audit.audited_changes["edited"], audit.user_id ]
  end

  test "a change that does not touch what was approved leaves the approval alone" do
    agent_user = create(:user, company: @company)
    server = create(:mcp_server, scope: @project, origin: "builder", created_by: agent_user, reviewed_by: agent_user)

    patch company_project_mcp_server_path(@project, server), params: { mcp_server: { enabled: false } }

    assert_equal [ agent_user.id, false ], [ server.reload.reviewed_by_id, server.enabled ]
    assert_empty Audit.where(auditable: server, action: "authoring.approved")
  end

  test "editing a proposal's description leaves it waiting and does not approve it" do
    server = create(:mcp_server, :proposed, scope: @project)

    patch company_project_mcp_server_path(@project, server), params: { mcp_server: { description: "Reworded" } }

    server.reload
    assert_equal "Reworded", server.description
    assert_not server.reviewed?
    assert_not server.enabled?
    assert_empty Audit.where(auditable: server, action: "authoring.approved")
  end

  test "switching a proposal on through the form is refused with the reason" do
    server = create(:mcp_server, :proposed, scope: @project)

    patch company_project_mcp_server_path(@project, server), params: { mcp_server: { enabled: true } }

    assert_not server.reload.enabled?
    assert_not server.reviewed?
    follow_redirect!
    assert_inertia_props { |props| props[:errors].to_s.include?("needs a review") }
  end

  test "an impersonated session cannot create a reviewed server" do
    admin = create(:user, :admin, company: @company)
    UserSession.where(user: @user).update_all(impersonator_id: admin.id)

    assert_no_difference -> { MCPServer.count } do
      post company_project_mcp_servers_path(@project), params: { mcp_server: { name: "x", url: "https://mcp.test/v1", transport: "sse" } }
    end
  end

  def acme_entry(version, env: [])
    { "server" => { "name" => "io.github.acme/mcp", "title" => "Acme", "version" => version,
                    "packages" => [ { "registryType" => "npm", "identifier" => "@acme/mcp", "version" => version,
                                      "runtimeHint" => "npx", "transport" => { "type" => "stdio" },
                                      "environmentVariables" => env } ] },
      "_meta" => { "io.modelcontextprotocol.registry/official" => { "status" => "active", "isLatest" => true } } }
  end

  ACME_ENV = [ { "name" => "ACME_TOKEN", "isRequired" => true, "isSecret" => true } ].freeze

  def acme_update(origin: "builder", env: {})
    old = MCP::ConnectorManifest.normalize(acme_entry("1.0.0", env: ACME_ENV))
    attrs = MCP::ConnectorAttributes.build(manifest: old, target: old["targets"].first, values: env)
    agent_user = create(:user, company: @company)
    server = @project.mcp_servers.create!({ **attrs, origin: origin, created_by: agent_user, reviewed_by: agent_user,
                                            reviewed_at: Time.current })
    create(:connector, name: "io.github.acme/mcp", version: "2.0.0",
                       manifest: MCP::ConnectorManifest.normalize(acme_entry("2.0.0", env: ACME_ENV)))
    serve_acme(acme_entry("2.0.0", env: ACME_ENV))
    server
  end

  def serve_acme(body)
    stub_request(:get, "https://registry.modelcontextprotocol.io/v0.1/servers/io.github.acme%2Fmcp/versions/2.0.0")
      .to_return(status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" })
  end

  test "connector_update shows the new launch line and which stored values would follow it, never their values" do
    server = acme_update(env: { "ACME_TOKEN" => "tok_typed_secret" })

    get connector_update_company_project_mcp_server_path(@project, server), as: :json

    assert_response :success
    body = response.parsed_body
    assert_equal [ "npx @acme/mcp@1.0.0", "npx @acme/mcp@2.0.0", true ],
                 [ body.dig("from", "commandLine"), body.dig("to", "commandLine"), body["destinationChanged"] ]
    assert_equal [ { "id" => "env.ACME_TOKEN", "field" => "env", "key" => "ACME_TOKEN", "configItems" => [] } ], body["secrets"]
    assert_predicate body["digest"], :present?
    assert_no_match(/tok_typed_secret/, response.body)
  end

  test "update_connector keeps a reviewed server approved by the person who chose the version" do
    server = acme_update(env: { "ACME_TOKEN" => "config_item:ACME" })
    get connector_update_company_project_mcp_server_path(@project, server), as: :json
    digest = response.parsed_body["digest"]

    post update_connector_company_project_mcp_server_path(@project, server),
         params: { expected_digest: digest, confirmed_secrets: [ "env.ACME_TOKEN" ] }, as: :json

    assert_response :success
    server.reload
    assert_equal [ "2.0.0", { "ACME_TOKEN" => "config_item:ACME" } ], [ server.connector_version, server.env ]
    assert_equal [ @user.id, true ], [ server.reviewed_by_id, server.enabled ]
    assert Audit.where(auditable: server, action: "authoring.approved").sole.audited_changes["edited"]
    bindings = Audit.where(auditable: server, action: "authoring.secret_bound").sole.audited_changes["bindings"]
    assert_equal [ "env.ACME_TOKEN → npx @acme/mcp@2.0.0" ], bindings
  end

  test "update_connector drops a stored value the person did not confirm for the new launch line" do
    server = acme_update(env: { "ACME_TOKEN" => "config_item:ACME" })
    get connector_update_company_project_mcp_server_path(@project, server), as: :json

    post update_connector_company_project_mcp_server_path(@project, server),
         params: { expected_digest: response.parsed_body["digest"] }, as: :json

    assert_response :success
    assert_equal [ "ACME_TOKEN" ], response.parsed_body["droppedSecrets"].pluck("key")
    assert_equal({}, server.reload.env)
  end

  test "update_connector refuses a plan the registry changed after it was shown" do
    server = acme_update(env: { "ACME_TOKEN" => "config_item:ACME" })
    get connector_update_company_project_mcp_server_path(@project, server), as: :json
    digest = response.parsed_body["digest"]
    moved = acme_entry("2.0.0", env: ACME_ENV)
    moved["server"]["packages"].first["runtimeHint"] = "uvx"
    serve_acme(moved)

    post update_connector_company_project_mcp_server_path(@project, server),
         params: { expected_digest: digest, confirmed_secrets: [ "env.ACME_TOKEN" ] }, as: :json

    assert_response :conflict
    assert_equal [ "1.0.0", { "ACME_TOKEN" => "config_item:ACME" } ], [ server.reload.connector_version, server.env ]
  end

  test "update_connector needs the digest of the update that was shown" do
    server = acme_update

    post update_connector_company_project_mcp_server_path(@project, server), as: :json

    assert_response :unprocessable_content
    assert_equal "1.0.0", server.reload.connector_version
  end
end
