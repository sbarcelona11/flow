# frozen_string_literal: true

require "test_helper"

class Rest::OauthTokensTest < ActiveSupport::TestCase
  include SecretLeakAssertions

  TOKEN_URL = "https://auth.example.com/oauth/token"
  CLIENT_SECRET = "pxk_live_7Hq2ZtR9mWb4Nc8VxL1aPe6Ks3Dy5Fg0Ju"
  REFRESH_SECRET = "rtk_live_Zm4Qw8Lp2Xc6Vb0Nt3Hy7Ja9Ud5Se1Kf"

  setup do
    resolve_hosts_publicly!
    @project = create(:project, :standalone)
    create(:config_item, name: "CRM_CLIENT_ID", value: "cid-1", scope: @project)
    create(:config_item, :secret, name: "CRM_CLIENT_SECRET", value: CLIENT_SECRET, scope: @project)
    @provider = FakeOauth2Provider.new(token_url: TOKEN_URL, authorization_url: "https://auth.example.com/authorize").install!
  end

  def connector(flow: "client_credentials", **config)
    base = { "flow" => flow, "token_url" => TOKEN_URL, "client_id_item" => "CRM_CLIENT_ID", "client_secret_item" => "CRM_CLIENT_SECRET" }
    base["authorization_url"] = "https://auth.example.com/authorize" if flow == "authorization_code"
    create(:api_connector, scope: @project, auth_type: "oauth2", base_url: "https://api.example.com/v1", auth_config: base.merge(config.stringify_keys))
  end

  def connect(connector, access_token: "at-0", refresh_token: "rt-0", expires_at: 1.hour.from_now, resource: "https://api.example.com")
    cred = OauthCredential.new(owner: @project, api_connector: connector, provider: OauthCredential::CONNECTOR_PROVIDER,
                               grant_type: "authorization_code", resource: resource, status: :active, expires_at: expires_at)
    cred.access_token = access_token
    cred.refresh_token = refresh_token
    cred.save!
    cred
  end

  test "client credentials fetches a token at first use and stores it encrypted" do
    conn = connector(scopes: %w[read write])
    @provider.issue(access_token: "at-1")

    assert_equal "at-1", Rest::OauthTokens.access_token(conn)

    request = @provider.token_requests.sole
    assert_equal [ "client_credentials", "read write" ], [ request[:grant_type], request[:params]["scope"] ]
    cred = OauthCredential.current_for_connector(conn)
    assert_equal [ "client_credentials", "https://api.example.com" ], [ cred.grant_type, cred.resource ]
    assert_not_equal "at-1", cred.encrypted_access_token
    assert_equal "at-1", cred.access_token
  end

  test "client credentials reuses a valid token and fetches again near expiry" do
    conn = connector
    @provider.issue(access_token: "at-1", expires_in: 3600)
    @provider.issue(access_token: "at-2", expires_in: 3600)

    freeze_time do
      assert_equal "at-1", Rest::OauthTokens.access_token(conn)
      assert_equal "at-1", Rest::OauthTokens.access_token(conn)
      assert_equal 1, @provider.token_requests.size

      travel 55.minutes
      assert_equal "at-2", Rest::OauthTokens.access_token(conn)
    end
    assert_equal 2, @provider.token_requests.size
  end

  test "token_auth basic sends the client in the header only" do
    @project.config_items.find_by!(name: "CRM_CLIENT_ID").update!(value: "id:with space")
    @project.config_items.find_by!(name: "CRM_CLIENT_SECRET").update!(value: "s+e%c/ret:1")
    conn = connector(token_auth: "basic")
    @provider.issue(access_token: "at-1")

    Rest::OauthTokens.access_token(conn)

    request = @provider.token_requests.sole
    expected = "Basic #{Base64.strict_encode64('id%3Awith+space:s%2Be%25c%2Fret%3A1')}"
    assert_equal expected, request[:authorization]
    assert_not request[:params].key?("client_id")
    assert_not request[:params].key?("client_secret")
  end

  test "body sends client_id and client_secret in the body" do
    conn = connector(token_auth: "body")
    @provider.issue(access_token: "at-1")

    Rest::OauthTokens.access_token(conn)

    request = @provider.token_requests.sole
    assert_nil request[:authorization]
    assert_equal [ "cid-1", CLIENT_SECRET ], request[:params].values_at("client_id", "client_secret")
  end

  test "authorization code without a credential raises NotConnected" do
    conn = connector(flow: "authorization_code")

    error = assert_raises(Rest::OauthTokens::NotConnected) { Rest::OauthTokens.access_token(conn) }

    assert_equal "#{conn.name} is not connected. Open it under Connectors and press Connect.", error.message
  end

  test "a credential connected for another base origin raises NotConnected" do
    conn = connector(flow: "authorization_code")
    connect(conn, resource: "https://other.example.com")

    assert_raises(Rest::OauthTokens::NotConnected) { Rest::OauthTokens.access_token(conn) }
  end

  test "an authorization-code token still valid is returned without a request" do
    conn = connector(flow: "authorization_code")
    connect(conn)

    assert_equal "at-0", Rest::OauthTokens.access_token(conn)
    assert_empty @provider.token_requests
  end

  test "an expired authorization-code token is refreshed with the refresh token" do
    conn = connector(flow: "authorization_code", token_auth: "basic")
    cred = connect(conn, expires_at: 1.minute.ago)
    @provider.issue(access_token: "at-1", refresh_token: "rt-1")

    assert_equal "at-1", Rest::OauthTokens.access_token(conn)

    request = @provider.token_requests.sole
    assert_equal [ "refresh_token", "rt-0" ], [ request[:grant_type], request[:params]["refresh_token"] ]
    assert_equal "rt-1", cred.reload.refresh_token
  end

  test "a connector that is no longer connectable is left out of the refresh sweep and never reaches the token host" do
    conn = connector(flow: "authorization_code")
    cred = connect(conn, expires_at: 1.minute.ago)
    assert_includes OauthCredential.refresh_due, cred
    conn.update_columns(package_revoked_at: Time.current, enabled: false)

    assert_not_includes OauthCredential.refresh_due, cred
    assert_equal :error, Oauth::TokenService.refresh_credential(cred.reload)
    assert_raises(Rest::OauthTokens::NotConnected) { Rest::OauthTokens.access_token(conn.reload) }
    assert_empty @provider.token_requests
  end

  test "a revoked connector does not fetch a client credentials token" do
    conn = connector
    conn.update_columns(archived_at: Time.current)

    assert_raises(Rest::OauthTokens::TokenUnavailable) { Rest::OauthTokens.access_token(conn) }
    assert_empty @provider.token_requests
  end

  test "archiving or revoking a connector deletes its stored credentials" do
    archived = connector(flow: "authorization_code")
    revoked = connector(flow: "authorization_code")
    connect(archived)
    connect(revoked)

    archived.archive!
    revoked.update!(package_revoked_at: Time.current, enabled: false)

    assert_equal [ 0, 0 ], [ archived, revoked ].map { |c| OauthCredential.for_api_connector(c).count }
  end

  test "a provider that issued no refresh token leaves the credential to expire" do
    conn = connector(flow: "authorization_code")
    cred = connect(conn, expires_at: 1.minute.ago, refresh_token: nil)

    assert_raises(Rest::OauthTokens::NotConnected) { Rest::OauthTokens.access_token(conn) }
    assert_equal 1, cred.reload.refresh_failure_count
    assert_empty @provider.token_requests
  end

  test "refresh_after_rejection refreshes once and does not refresh a token already replaced" do
    conn = connector(flow: "authorization_code")
    connect(conn)
    @provider.issue(access_token: "at-1", refresh_token: "rt-1")

    assert_equal "at-1", Rest::OauthTokens.refresh_after_rejection!(conn, "at-0")
    assert_equal "at-1", Rest::OauthTokens.refresh_after_rejection!(conn, "at-0")
    assert_equal 1, @provider.token_requests.size
  end

  test "refresh_after_rejection fetches a new client credentials token once" do
    conn = connector
    @provider.issue(access_token: "at-1")
    @provider.issue(access_token: "at-2")
    Rest::OauthTokens.access_token(conn)

    assert_equal "at-2", Rest::OauthTokens.refresh_after_rejection!(conn, "at-1")
    assert_equal "at-2", Rest::OauthTokens.refresh_after_rejection!(conn, "at-1")
    assert_equal 2, @provider.token_requests.size
  end

  test "exchange_code! stores the credential for the connector with who connected it" do
    conn = connector(flow: "authorization_code")
    user = create(:user)
    @provider.issue(access_token: "at-1", refresh_token: "rt-1", scope: "read")

    cred = Rest::OauthTokens.exchange_code!(conn, code: "code-1", code_verifier: "ver-1", connected_by: user)

    request = @provider.token_requests.sole
    assert_equal [ "authorization_code", "code-1", "ver-1", Oauth::Callback.redirect_uri ],
                 request[:params].values_at("grant_type", "code", "code_verifier", "redirect_uri")
    assert_equal [ "at-1", "rt-1", user, "https://api.example.com", "authorization_code" ],
                 [ cred.access_token, cred.refresh_token, cred.connected_by, cred.resource, cred.grant_type ]
    assert_equal "at-1", Rest::OauthTokens.access_token(conn)
  end

  test "status reports the connection state" do
    cc = connector
    assert_equal "connected", Rest::OauthTokens.status(cc)[:state]
    assert_nil Rest::OauthTokens.status(create(:api_connector, scope: @project))

    conn = connector(flow: "authorization_code")
    assert_equal "not_connected", Rest::OauthTokens.status(conn)[:state]
    assert Rest::OauthTokens.needs_connection?(conn)

    connect(conn)
    status = Rest::OauthTokens.status(conn)
    assert_equal [ "connected", "authorization_code" ], [ status[:state], status[:flow] ]
    assert_not Rest::OauthTokens.needs_connection?(conn)

    OauthCredential.current_for_connector(conn).update!(status: :error, refresh_error: "status=400")
    assert_equal [ "error", "status=400" ], Rest::OauthTokens.status(conn).values_at(:state, :last_error)
  end

  test "status asks to reconnect as soon as a refresh failed and the access token has run out" do
    conn = connector(flow: "authorization_code")
    cred = connect(conn, expires_at: 1.minute.ago)
    cred.mark_refresh_error!("status=400")

    assert_equal "active", cred.reload.status
    assert_equal [ "error", "status=400" ], Rest::OauthTokens.status(conn).values_at(:state, :last_error)
    assert Rest::OauthTokens.needs_connection?(conn)

    cred.update!(expires_at: 1.hour.from_now)
    assert_equal "connected", Rest::OauthTokens.status(conn)[:state]
  end

  test "a flow switch to client credentials drops the user's authorization-code credential" do
    conn = connector(flow: "authorization_code")
    connect(conn)
    conn.update!(auth_config: { "flow" => "client_credentials", "token_url" => TOKEN_URL, "client_id_item" => "CRM_CLIENT_ID",
                                "client_secret_item" => "CRM_CLIENT_SECRET" })
    @provider.issue(access_token: "machine-1")

    assert_equal "machine-1", Rest::OauthTokens.access_token(conn)

    cred = OauthCredential.current_for_connector(conn)
    assert_equal [ "client_credentials", nil ], [ cred.grant_type, cred.refresh_token ]
    assert_equal "client_credentials", @provider.token_requests.sole[:grant_type]
  end

  test "a flow switch back to authorization code needs a new connection" do
    conn = connector
    @provider.issue(access_token: "machine-1")
    Rest::OauthTokens.access_token(conn)
    conn.update!(auth_config: { "flow" => "authorization_code", "token_url" => TOKEN_URL, "authorization_url" => "https://auth.example.com/authorize",
                                "client_id_item" => "CRM_CLIENT_ID", "client_secret_item" => "CRM_CLIENT_SECRET" })

    assert_raises(Rest::OauthTokens::NotConnected) { Rest::OauthTokens.access_token(conn) }
  end

  test "a stale authorization-code row left by a write that skipped the model is never served as the machine token" do
    conn = connector
    stale = connect(conn, access_token: "user-token", refresh_token: "user-rt")
    @provider.issue(access_token: "machine-1")

    assert_equal "machine-1", Rest::OauthTokens.access_token(conn)

    assert_equal [ stale.id, "client_credentials", nil ], stale.reload.then { |c| [ c.id, c.grant_type, c.refresh_token ] }
  end

  test "a stale expired authorization-code row is reset before a client credentials token is stored" do
    conn = connector
    stale = connect(conn, access_token: "user-token", refresh_token: "user-rt", expires_at: 1.minute.ago)
    @provider.issue(access_token: "machine-1")
    @provider.issue(access_token: "machine-2")

    assert_equal "machine-1", Rest::OauthTokens.access_token(conn)
    assert_equal "machine-2", Rest::OauthTokens.refresh_after_rejection!(conn, "machine-1")
    assert_equal [ "client_credentials", nil ], stale.reload.then { |c| [ c.grant_type, c.refresh_token ] }
  end

  test "a status reports who connected as an id and name" do
    conn = connector(flow: "authorization_code")
    user = create(:user)
    connect(conn).update!(connected_by: user)

    assert_equal({ id: user.id, name: user.name }, Rest::OauthTokens.status(conn)[:connected_by])

    user.destroy!
    assert_equal({ id: nil, name: User::DELETED_DISPLAY_NAME }, Rest::OauthTokens.status(conn)[:connected_by])
  end

  test "creating the client credentials row inside a transaction survives a concurrent insert" do
    conn = connector
    @provider.issue(access_token: "machine-1")
    real = OauthCredential.method(:for_api_connector)
    raced = false
    OauthCredential.singleton_class.send(:define_method, :for_api_connector) do |c|
      unless raced
        raced = true
        winner = new(owner: c.scope, api_connector: c, provider: OauthCredential::CONNECTOR_PROVIDER, grant_type: "client_credentials", resource: "https://api.example.com")
        winner.save!
        next OauthCredential.none
      end
      real.call(c)
    end

    token = OauthCredential.transaction { Rest::OauthTokens.access_token(conn) }

    assert_equal "machine-1", token
  ensure
    OauthCredential.singleton_class.send(:define_method, :for_api_connector, real) if real
  end

  test "exchange_code! reuses a row a concurrent connection created" do
    conn = connector(flow: "authorization_code")
    existing = nil
    real = OauthCredential.method(:for_api_connector)
    raced = false
    OauthCredential.singleton_class.send(:define_method, :for_api_connector) do |c|
      unless raced
        raced = true
        existing = new(owner: c.scope, api_connector: c, provider: OauthCredential::CONNECTOR_PROVIDER, grant_type: "authorization_code", resource: "https://api.example.com")
        existing.save!
        next OauthCredential.none
      end
      real.call(c)
    end
    @provider.issue(access_token: "at-1", refresh_token: "rt-1")

    cred = Rest::OauthTokens.exchange_code!(conn, code: "c", code_verifier: "v", connected_by: create(:user))

    assert_equal [ "authorization_code", "at-1" ], [ cred.grant_type, cred.access_token ]
    assert_equal 1, OauthCredential.for_api_connector(conn).count
  ensure
    OauthCredential.singleton_class.send(:define_method, :for_api_connector, real) if real
  end

  test "a token URL that now resolves to a private address sends nothing" do
    conn = connector
    UrlSafetyValidator.stubs(:resolved_addresses).returns([ IPAddr.new("10.0.0.5") ])

    assert_raises(Rest::OauthTokens::TokenUnavailable) { Rest::OauthTokens.access_token(conn) }
    assert_not_requested :post, TOKEN_URL
    assert_empty @provider.token_requests
  end

  test "a token endpoint that redirects is a failure" do
    conn = connector
    @provider.redirect_next(location: "https://elsewhere.example.com/token")

    error = assert_raises(Rest::OauthTokens::TokenUnavailable) { Rest::OauthTokens.access_token(conn) }

    assert_equal "#{conn.name} could not get a token (status=302). Check its client ID and secret.", error.message
    assert_not_requested :get, "https://elsewhere.example.com/token"
    assert_not_requested :post, "https://elsewhere.example.com/token"
  end

  test "a failure names the status" do
    conn = connector
    @provider.reject_next(status: 401, error: "invalid_client")

    error = assert_raises(Rest::OauthTokens::TokenUnavailable) { Rest::OauthTokens.access_token(conn) }

    assert_equal "#{conn.name} could not get a token (status=401). Check its client ID and secret.", error.message
  end

  test "no secret reaches the error or refresh_error" do
    conn = connector(flow: "authorization_code")
    cred = connect(conn, expires_at: 1.minute.ago, refresh_token: REFRESH_SECRET)
    @provider.reject_next(status: 400, body: "invalid request for #{CLIENT_SECRET} with #{REFRESH_SECRET}")
    io = StringIO.new
    previous = Rails.logger
    error = begin
      Rails.logger = ActiveSupport::Logger.new(io)
      assert_raises(Rest::OauthTokens::NotConnected) { Rest::OauthTokens.access_token(conn) }
    ensure
      Rails.logger = previous
    end
    [ error.message, cred.reload.refresh_error, io.string ].each do |text|
      assert_no_secret text, CLIENT_SECRET
      assert_no_secret text, REFRESH_SECRET
    end
    assert_equal "status=400", cred.refresh_error

    cc = connector(token_auth: "body")
    @provider.reject_next(status: 400, body: "echo #{CLIENT_SECRET}")
    failure = assert_raises(Rest::OauthTokens::TokenUnavailable) { Rest::OauthTokens.access_token(cc) }
    assert_no_secret failure.message, CLIENT_SECRET
    assert_no_secret OauthCredential.current_for_connector(cc).refresh_error.to_s, CLIENT_SECRET
  end
end
