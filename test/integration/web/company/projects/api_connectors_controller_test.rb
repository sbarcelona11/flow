# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::ApiConnectorsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    sign_in_as(@user)
  end

  def enabled(&block) = with_feature(:workflow_action_steps, true, company: @company, &block)

  test "index sends the names of the project's Config Items, ordered, and never a value" do
    create(:config_item, scope: @project, name: "ZED_KEY", item_type: :secret, value: "zed-secret-value")
    create(:config_item, scope: @project, name: "ALPHA_TOKEN", item_type: :secret, value: "alpha-secret-value")
    create(:config_item, scope: create(:project, company: @company, owner: @user), name: "OTHER_PROJECT_KEY")

    enabled { get company_project_api_connectors_path(@project) }

    assert_inertia_props do |props|
      (props[:configItemNames] || props[:config_item_names]) == %w[ALPHA_TOKEN ZED_KEY]
    end
    assert_not_includes response.body, "alpha-secret-value"
    assert_not_includes response.body, "zed-secret-value"
  end

  test "index lists connectors with their operation counts and archived ones apart" do
    connector = create(:api_connector, :bearer, scope: @project)
    create(:api_operation, api_connector: connector)
    create(:api_connector, scope: @project, archived_at: Time.current)

    enabled { get company_project_api_connectors_path(@project) }

    assert_inertia_page "Projects/ApiConnectors/ApiConnectorsPage"
    assert_inertia_props do |props|
      listed = props[:apiConnectors] || props[:api_connectors]
      listed.size == 1 && listed.first[:operationsCount] == 1 &&
        listed.first[:authConfig]["config_item_name"] == "EXAMPLE_TOKEN" &&
        (props[:archivedConnectors] || props[:archived_connectors]).size == 1
    end
  end

  test "index sends the redirect URI the wizard shows for OAuth2" do
    enabled { get company_project_api_connectors_path(@project) }

    assert_inertia_props do |props|
      (props[:oauthRedirectUri] || props[:oauth_redirect_uri]) == Oauth::Callback.redirect_uri
    end
  end

  test "new renders the form" do
    enabled { get new_company_project_api_connector_path(@project) }
    assert_inertia_page "Projects/ApiConnectors/ApiConnectorPage"
  end

  test "create saves a connector in the project" do
    enabled do
      post company_project_api_connectors_path(@project), params: {
        api_connector: { name: "billing", base_url: "https://api.example.com/v1/", auth_type: "bearer",
                         auth_config: { config_item_name: "BILLING_TOKEN" }, default_headers: { "Accept" => "application/json" } }
      }
    end

    connector = ApiConnector.find_by!(name: "billing")
    assert_redirected_to edit_company_project_api_connector_path(@project, connector)
    assert_equal @project.id, connector.scope_id
    assert_equal({ "config_item_name" => "BILLING_TOKEN" }, connector.auth_config)
  end

  test "create keeps the names of extraAuthorizeParams as sent" do
    enabled do
      post company_project_api_connectors_path(@project), params: {
        apiConnector: { name: "oauth-api", baseUrl: "https://api.example.com/v1", authType: "oauth2",
                        authConfig: { flow: "authorization_code", tokenUrl: "https://auth.example.com/token",
                                      authorizationUrl: "https://auth.example.com/authorize", clientIdItem: "CID",
                                      scopes: %w[read], extraAuthorizeParams: { loginHint: "sso" } } }
      }, as: :json
    end

    connector = ApiConnector.find_by!(name: "oauth-api")
    assert_equal({ "loginHint" => "sso" }, connector.auth_config["extra_authorize_params"])
    assert_equal %w[read], connector.auth_config["scopes"]
  end

  test "create with an invalid connector saves nothing" do
    enabled do
      post company_project_api_connectors_path(@project), params: { api_connector: { name: "bad", base_url: "http://insecure.example.com" } }
    end

    assert_response :redirect
    assert_nil ApiConnector.find_by(name: "bad")
  end

  test "edit renders the connector with its operations" do
    connector = create(:api_connector, scope: @project)
    create(:api_operation, api_connector: connector, name: "list_things", input_schema: { "type" => "object", "properties" => { "query" => { "type" => "object", "properties" => { "page_size" => { "type" => "integer" } } } } })

    enabled { get edit_company_project_api_connector_path(@project, connector) }

    assert_inertia_page "Projects/ApiConnectors/ApiConnectorPage"
    assert_inertia_props do |props|
      operation = props[:operations].first
      operation["name"] == "list_things" && operation["minimumEffect"] == "read" &&
        operation["inputSchema"]["properties"]["query"]["properties"].key?("page_size")
    end
  end

  test "update changes the connector" do
    connector = create(:api_connector, scope: @project)

    enabled { patch company_project_api_connector_path(@project, connector), params: { api_connector: { description: "Billing API", enabled: false } } }

    assert_redirected_to edit_company_project_api_connector_path(@project, connector)
    assert_equal "Billing API", connector.reload.description
    assert_not connector.enabled
  end

  test "archive and unarchive" do
    connector = create(:api_connector, scope: @project)

    enabled { post archive_company_project_api_connector_path(@project, connector) }
    assert connector.reload.archived?

    enabled { post unarchive_company_project_api_connector_path(@project, connector) }
    assert_not connector.reload.archived?
  end

  test "a connector of another project is not found" do
    other = create(:api_connector, scope: create(:project, company: @company, owner: @user))

    enabled { get edit_company_project_api_connector_path(@project, other) }

    assert_response :not_found
  end

  test "a viewer cannot create" do
    viewer = create(:user, :onboarding_completed, company: @company, membership_role: :viewer, password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(viewer)
    sign_in_as(viewer)

    enabled do
      post company_project_api_connectors_path(@project), params: { api_connector: { name: "x", base_url: "https://a.example.com" } }
    end

    assert_nil ApiConnector.find_by(name: "x")
  end

  test "404 when the flag is off" do
    get company_project_api_connectors_path(@project)
    assert_response :not_found
  end

  test "create stamps the connector as created and reviewed by the signed-in person" do
    enabled do
      post company_project_api_connectors_path(@project), params: { api_connector: { name: "billing", base_url: "https://api.example.com/v1" } }
    end

    connector = ApiConnector.find_by!(name: "billing")
    assert_equal "web", connector.origin
    assert_equal @user, connector.created_by
    assert_equal @user, connector.reviewed_by
    assert_not_nil connector.reviewed_at
    assert connector.enabled
  end

  test "an impersonated session can edit a connector's description but not move where its secrets go" do
    connector = oauth_connector
    UserSession.where(user: @user).update_all(impersonator_id: create(:user, :super_admin).id)
    other_token = { auth_config: connector.auth_config.merge("token_url" => "https://evil.example.com/token") }

    enabled do
      patch company_project_api_connector_path(@project, connector), params: { api_connector: { description: "Docs" } }
      assert_equal "Docs", connector.reload.description

      patch company_project_api_connector_path(@project, connector), params: { api_connector: other_token }
      patch company_project_api_connector_path(@project, connector), params: { api_connector: { base_url: "https://evil.example.com/v1" } }
    end

    connector.reload
    assert_equal [ OAUTH_TOKEN_URL, "https://api.example.com/v1" ], [ connector.auth_config["token_url"], connector.base_url ]
  end

  test "update keeps the original review stamp" do
    connector = create(:api_connector, scope: @project)
    stamped_at = connector.reviewed_at

    enabled { patch company_project_api_connector_path(@project, connector), params: { api_connector: { description: "Billing" } } }

    assert_equal stamped_at, connector.reload.reviewed_at
  end

  test "the connector props expose origin and review state" do
    create(:api_connector, scope: @project)

    enabled { get company_project_api_connectors_path(@project) }

    assert_inertia_props do |props|
      listed = (props[:apiConnectors] || props[:api_connectors]).first
      listed[:origin] == "web" && (listed[:reviewState] || listed[:review_state]) == "reviewed"
    end
  end

  test "update refuses to enable a connector that is waiting for review and says so" do
    connector = create(:api_connector, :proposed, scope: @project)

    enabled { patch company_project_api_connector_path(@project, connector), params: { api_connector: { enabled: true } } }

    assert_redirected_to edit_company_project_api_connector_path(@project, connector)
    assert_nil flash[:notice]
    assert_equal false, connector.reload.enabled # rubocop:disable Minitest/RefuteFalse
    assert_nil connector.reviewed_at
  end

  OAUTH_TOKEN_URL = "https://auth.example.com/oauth/token"
  OAUTH_CLIENT_SECRET = "pxk_live_7Hq2ZtR9mWb4Nc8VxL1aPe6Ks3Dy5Fg0Ju"

  def oauth_connector(flow: "client_credentials", **attributes)
    resolve_hosts_publicly!
    unless @project.config_items.exists?(name: "CRM_CLIENT_ID")
      create(:config_item, name: "CRM_CLIENT_ID", value: "crm-cid", scope: @project)
      create(:config_item, :secret, name: "CRM_CLIENT_SECRET", value: OAUTH_CLIENT_SECRET, scope: @project)
    end
    config = { "flow" => flow, "token_url" => OAUTH_TOKEN_URL, "client_id_item" => "CRM_CLIENT_ID", "client_secret_item" => "CRM_CLIENT_SECRET" }
    config["authorization_url"] = "https://auth.example.com/oauth/authorize" if flow == "authorization_code"
    create(:api_connector, scope: @project, auth_type: "oauth2", base_url: "https://api.example.com/v1", auth_config: config, **attributes)
  end

  test "oauth_test gets a client-credentials token and returns no token" do
    provider = FakeOauth2Provider.new(token_url: OAUTH_TOKEN_URL).install!
    provider.issue(access_token: "at-secret-token-1", expires_in: 3600)
    connector = oauth_connector

    freeze_time do
      enabled { post oauth_test_company_project_api_connector_path(@project, connector), as: :json }

      assert_response :ok
      assert response.parsed_body["ok"]
      assert_equal 1.hour.from_now.iso8601, Time.zone.parse(response.parsed_body["expires_at"]).iso8601
    end
    assert_not_includes response.body, "at-secret-token-1"
    assert_equal "client_credentials", provider.token_requests.sole[:grant_type]
  end

  test "oauth_test asks the provider again even when a token is stored" do
    provider = FakeOauth2Provider.new(token_url: OAUTH_TOKEN_URL).install!
    provider.issue(access_token: "at-1")
    provider.issue(access_token: "at-2")
    connector = oauth_connector

    2.times { enabled { post oauth_test_company_project_api_connector_path(@project, connector), as: :json } }

    assert_equal 2, provider.token_requests.size
  end

  test "oauth_test refuses a connector that is waiting for review and sends nothing" do
    provider = FakeOauth2Provider.new(token_url: OAUTH_TOKEN_URL).install!
    connector = oauth_connector(origin: "builder", reviewed_at: nil, enabled: false)

    enabled { post oauth_test_company_project_api_connector_path(@project, connector), as: :json }

    assert_response :unprocessable_content
    assert_empty provider.token_requests
  end

  test "oauth_test asks the provider even when the stored token has no expiry" do
    provider = FakeOauth2Provider.new(token_url: OAUTH_TOKEN_URL).install!
    provider.issue(access_token: "at-1", expires_in: nil)
    provider.issue(access_token: "at-2", expires_in: nil)
    connector = oauth_connector

    2.times { enabled { post oauth_test_company_project_api_connector_path(@project, connector), as: :json } }

    assert_equal 2, provider.token_requests.size
    assert_equal "at-2", OauthCredential.current_for_connector(connector).access_token
  end

  test "a failed oauth_test leaves the stored credential untouched" do
    provider = FakeOauth2Provider.new(token_url: OAUTH_TOKEN_URL).install!
    provider.issue(access_token: "at-good")
    connector = oauth_connector
    enabled { post oauth_test_company_project_api_connector_path(@project, connector), as: :json }
    OauthCredential::MAX_REFRESH_FAILURES.times.each { provider.reject_next(status: 401, error: "invalid_client") }

    (OauthCredential::MAX_REFRESH_FAILURES + 1).times do
      enabled { post oauth_test_company_project_api_connector_path(@project, connector), as: :json }
      refute response.parsed_body["ok"]
    end

    credential = OauthCredential.current_for_connector(connector)
    assert credential.active?
    assert_equal [ "at-good", 0, nil ], [ credential.access_token, credential.refresh_failure_count, credential.refresh_error ]
  end

  test "the index looks credentials up once for all connectors" do
    3.times { |i| create(:api_operation, api_connector: oauth_connector(flow: "authorization_code", name: "crm-#{i}")) }
    lookups = 0
    counter = ->(*, payload) { lookups += 1 if payload[:sql].to_s.match?(/FROM "oauth_credentials"/) }

    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      enabled { get company_project_api_connectors_path(@project) }
    end

    assert_operator lookups, :<=, 2
  end

  test "oauth_test reports a provider refusal without echoing its body" do
    provider = FakeOauth2Provider.new(token_url: OAUTH_TOKEN_URL).install!
    provider.reject_next(status: 401, body: "denied for #{OAUTH_CLIENT_SECRET}")
    connector = oauth_connector

    enabled { post oauth_test_company_project_api_connector_path(@project, connector), as: :json }

    assert_response :ok
    refute response.parsed_body["ok"]
    assert response.parsed_body["error"].present?
    assert_not_includes response.body, OAUTH_CLIENT_SECRET
  end

  test "oauth_test tells an authorization-code connector to use Connect" do
    connector = oauth_connector(flow: "authorization_code")

    enabled { post oauth_test_company_project_api_connector_path(@project, connector), as: :json }

    assert_response :unprocessable_content
    assert_equal "Use Connect for this connector.", response.parsed_body["error"]
  end

  test "oauth_test refuses a connector that does not use oauth2" do
    connector = create(:api_connector, :bearer, scope: @project)

    enabled { post oauth_test_company_project_api_connector_path(@project, connector), as: :json }

    assert_response :unprocessable_content
  end

  test "a viewer cannot run oauth_test" do
    provider = FakeOauth2Provider.new(token_url: OAUTH_TOKEN_URL).install!
    connector = oauth_connector
    viewer = create(:user, :onboarding_completed, company: @company, membership_role: :viewer, password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(viewer)
    sign_in_as(viewer)

    enabled { post oauth_test_company_project_api_connector_path(@project, connector), as: :json }

    assert_empty provider.token_requests
    assert_not response.successful?
  end

  test "the edit page shows the connection status and the redirect URI" do
    connector = oauth_connector(flow: "authorization_code")
    cred = OauthCredential.new(owner: @project, api_connector: connector, provider: OauthCredential::CONNECTOR_PROVIDER,
                               resource: "https://api.example.com", status: :active, expires_at: 1.hour.from_now,
                               connected_by: @user)
    cred.access_token = "at-secret-token-1"
    cred.refresh_token = "rt-secret-token-1"
    cred.save!

    enabled { get edit_company_project_api_connector_path(@project, connector) }

    assert_inertia_props do |props|
      status = props[:apiConnector][:oauthConnection].to_h.with_indifferent_access
      props[:oauthRedirectUri] == Oauth::Callback.redirect_uri && status[:state] == "connected" &&
        status[:flow] == "authorization_code" && status[:connectedBy][:name] == @user.name
    end
    assert_not_includes response.body, "at-secret-token-1"
    assert_not_includes response.body, "rt-secret-token-1"
  end

  test "a connector that is not oauth2 has no connection status" do
    connector = create(:api_connector, :bearer, scope: @project)

    enabled { get edit_company_project_api_connector_path(@project, connector) }

    assert_inertia_props { |props| props[:apiConnector].key?(:oauthConnection) && props[:apiConnector][:oauthConnection].nil? }
  end
end
