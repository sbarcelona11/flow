# frozen_string_literal: true

require "test_helper"

class ApiConnectorTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
  end

  def build_connector(**attrs)
    build(:api_connector, scope: @project, **attrs)
  end

  test "a valid connector saves with tenant columns filled" do
    connector = build_connector
    assert connector.save, connector.errors.full_messages.to_sentence
    assert_equal @project.id, connector.project_id
    assert_equal @project.company_id, connector.company_id
    assert_equal "api.example.com", connector.host
  end

  test "refuses an http base URL" do
    connector = build_connector(base_url: "http://api.example.com")

    assert_not connector.valid?
    assert_includes connector.errors[:base_url], "must use https"
  end

  test "refuses a private address" do
    connector = build_connector(base_url: "https://10.0.0.5/v1")

    assert_not connector.valid?
    assert_includes connector.errors[:base_url], "cannot point to private or internal network addresses"
  end

  test "an oauth2 token_url that resolves to a private address is invalid" do
    UrlSafetyValidator.stubs(:resolved_addresses).returns([ IPAddr.new("10.0.0.5") ])
    config = { "flow" => "client_credentials", "token_url" => "https://auth.example.com/token", "client_id_item" => "CID", "client_secret_item" => "CS" }
    connector = build_connector(auth_type: "oauth2", auth_config: config)

    assert_not connector.valid?
    assert_includes connector.errors[:auth_config], "token_url cannot point to private or internal network addresses"
  end

  test "an oauth2 URL problem is reported once" do
    config = { "flow" => "authorization_code", "token_url" => "http://auth.example.com/token", "authorization_url" => "https://auth.example.com/a",
               "client_id_item" => "CID" }
    connector = build_connector(auth_type: "oauth2", auth_config: config)

    assert_not connector.valid?
    assert_equal [ "token_url must use https" ], connector.errors[:auth_config]
  end

  test "an oauth2 connector with public URLs is valid" do
    config = { "flow" => "authorization_code", "token_url" => "https://auth.example.com/token", "authorization_url" => "https://auth.example.com/a",
               "client_id_item" => "CID", "scopes" => [ "read" ] }

    assert build_connector(auth_type: "oauth2", auth_config: config).valid?
  end

  OAUTH_CONFIG = { "flow" => "authorization_code", "token_url" => "https://auth.example.com/token", "authorization_url" => "https://auth.example.com/a",
                   "client_id_item" => "CID", "scopes" => [ "read" ] }.freeze

  def connected_oauth_connector
    connector = create(:api_connector, scope: @project, auth_type: "oauth2", auth_config: OAUTH_CONFIG)
    create(:oauth_credential, :for_connector, api_connector: connector)
    connector
  end

  test "changing scopes, token host, authorization host, client id item or base origin forgets the credential" do
    {
      "scopes" => { auth_config: OAUTH_CONFIG.merge("scopes" => %w[read write]) },
      "token host" => { auth_config: OAUTH_CONFIG.merge("token_url" => "https://login.example.com/token") },
      "authorization host" => { auth_config: OAUTH_CONFIG.merge("authorization_url" => "https://login.example.com/a") },
      "client id item" => { auth_config: OAUTH_CONFIG.merge("client_id_item" => "OTHER_CID") },
      "base origin" => { base_url: "https://other.example.com/v1" }
    }.each do |field, change|
      connector = connected_oauth_connector

      connector.update!(change)

      assert_equal 0, OauthCredential.for_api_connector(connector).count, field
    end
  end

  test "changing the client secret item or the token auth forgets the credential" do
    { "client_secret_item" => "OTHER_SECRET", "token_auth" => "basic" }.each do |field, value|
      connector = connected_oauth_connector
      connector.update_column(:auth_config, OAUTH_CONFIG.merge("client_secret_item" => "SECRET1"))

      connector.update!(auth_config: OAUTH_CONFIG.merge("client_secret_item" => "SECRET1").merge(field => value))

      assert_equal 0, OauthCredential.for_api_connector(connector).count, field
      OauthCredential.delete_all
    end
  end

  test "changing the description or the token path keeps the credential" do
    connector = connected_oauth_connector

    connector.update!(description: "Our CRM", auth_config: OAUTH_CONFIG.merge("token_url" => "https://auth.example.com/oauth/token"))

    assert_equal 1, OauthCredential.for_api_connector(connector).count
  end

  test "changing the auth type away from oauth2 forgets the credential" do
    connector = connected_oauth_connector

    connector.update!(auth_type: "bearer", auth_config: { "config_item_name" => "API_TOKEN" })

    assert_equal 0, OauthCredential.for_api_connector(connector).count
  end

  test "the oauth identity is nil unless the connector signs in with oauth2" do
    assert_nil build_connector.oauth_identity
    assert_equal "auth.example.com", build_connector(auth_type: "oauth2", auth_config: OAUTH_CONFIG).oauth_identity["token_host"]
  end

  test "refuses a literal Authorization default header" do
    connector = build_connector(default_headers: { "Authorization" => "Bearer abc" })

    assert_not connector.valid?
    assert_match(/Authorization looks like a credential/, connector.errors[:default_headers].first)
  end

  test "refuses key, token and secret header names but allows plain ones" do
    %w[X-Api-Key X-Auth-Token Client-Secret Cookie].each do |header|
      assert_not build_connector(default_headers: { header => "v" }).valid?, "#{header} accepted"
    end
    assert build_connector(default_headers: { "Accept" => "application/json", "X-Tenant" => "acme" }).valid?
  end

  test "refuses default headers that control the transport" do
    %w[Host content-length TRANSFER-ENCODING Connection].each do |header|
      connector = build_connector(default_headers: { header => "v" })

      assert_not connector.valid?, "#{header} accepted"
      assert_match(/#{header} is set by Aixle Flow/i, connector.errors[:default_headers].first)
    end
  end

  test "bearer auth needs a config item name" do
    connector = build_connector(auth_type: "bearer", auth_config: {})
    assert_not connector.valid?
    assert_match(/config_item_name is required/, connector.errors[:auth_config].first)

    connector.auth_config = { "config_item_name" => "not a name" }
    assert_not connector.valid?

    connector.auth_config = { "config_item_name" => "STRIPE_KEY" }
    assert connector.valid?, connector.errors.full_messages.to_sentence
  end

  test "api key auth needs its header name or query parameter" do
    assert_not build_connector(auth_type: "api_key_header", auth_config: { "config_item_name" => "K" }).valid?
    assert build_connector(auth_type: "api_key_header",
                           auth_config: { "config_item_name" => "K", "header_name" => "X-Api-Key" }).valid?
    assert_not build_connector(auth_type: "api_key_query", auth_config: { "config_item_name" => "K" }).valid?
    assert build_connector(auth_type: "api_key_query",
                           auth_config: { "config_item_name" => "K", "query_param" => "api_key" }).valid?
  end

  test "an api key header can't be a transport or framing header" do
    %w[Host content-length Transfer-Encoding Connection Accept-Encoding Content-Type Accept TE Upgrade Expect
       Keep-Alive Trailer].each do |header|
      connector = build_connector(auth_type: "api_key_header", auth_config: { "config_item_name" => "K", "header_name" => header })

      assert_not connector.valid?, "#{header} accepted"
      assert_match(/header_name #{header} is set by Aixle Flow/i, connector.errors[:auth_config].first)
    end
  end

  test "basic auth needs a username and a password item" do
    assert_not build_connector(auth_type: "basic", auth_config: { "username_item" => "U" }).valid?
    assert build_connector(auth_type: "basic",
                           auth_config: { "username_item" => "API_USER", "password_item" => "API_PASS" }).valid?
  end

  test "an unknown auth type is refused" do
    assert_not build_connector(auth_type: "oauth").valid?
  end

  test "names are unique per project among live connectors" do
    create(:api_connector, scope: @project, name: "billing")

    assert_not build_connector(name: "billing").valid?
    assert build_connector(name: "billing", scope: create(:project, :standalone)).valid?
  end

  test "archiving keeps operations but hides the connector" do
    connector = create(:api_connector, scope: @project)
    operation = create(:api_operation, api_connector: connector)

    connector.archive!

    assert connector.archived?
    assert_not_includes ApiConnector.for_project(@project), connector
    assert ApiOperation.exists?(operation.id)
    assert build_connector(name: connector.name).valid?
  end

  test "only a project can scope a connector" do
    connector = build(:api_connector, scope: @project.company)

    assert_not connector.valid?
    assert_includes connector.errors[:scope_type], "must be a project"
  end

  test "refuses userinfo, a query, a fragment and a blank host in the base URL" do
    [ "https://u:p@api.example.com", "https://api.example.com/?x=1", "https://api.example.com/#a",
      "https:///v1" ].each do |url|
      assert_not build_connector(base_url: url).valid?, "#{url} accepted"
    end
  end

  test "keeps a base path and strips the trailing slash" do
    connector = build_connector(base_url: "https://api.example.com/v1/")

    assert connector.save, connector.errors.full_messages.to_sentence
    assert_equal "https://api.example.com/v1", connector.reload.base_url
  end

  test "archiving does not re-check the base URL" do
    connector = create(:api_connector, scope: @project)
    connector.update_columns(base_url: "https://10.0.0.5/v1")

    connector.archive!

    assert connector.reload.archived?
  end

  test "a new connector without a base URL is invalid" do
    connector = ApiConnector.new(name: "x", scope: @project)

    assert_not connector.valid?
    assert_includes connector.errors[:base_url], "can't be blank"
  end

  test "the database refuses an enabled row that was never reviewed" do
    record = build_connector.tap(&:save!)

    assert_raises(ActiveRecord::CheckViolation) { record.update_columns(reviewed_at: nil, enabled: true) }
  end

  test "the database refuses an origin it does not know" do
    record = build_connector.tap(&:save!)

    assert_raises(ActiveRecord::CheckViolation) { record.update_columns(origin: "robot") }
  end

  test "the database refuses to enable a rejected row" do
    record = build_connector(origin: "builder", reviewed_at: nil, enabled: false).tap(&:save!)

    assert_raises(ActiveRecord::CheckViolation) { record.update_columns(rejected_at: Time.current, enabled: true, reviewed_at: Time.current) }
  end

  test "a row saved with no stamp and no validation fails closed at the database" do
    record = build_connector
    record.reviewed_at = nil

    assert_raises(ActiveRecord::CheckViolation) { record.save!(validate: false) }
  end

  test "an enabled row with no review stamp is a readable validation error" do
    record = build_connector
    record.reviewed_at = nil

    assert_not record.valid?
    assert_includes record.errors[:enabled], "needs a review before it can be enabled"
  end

  test "a row with no origin is refused" do
    record = build_connector
    record.origin = nil

    assert_not record.valid?
    assert record.errors[:origin].any?
  end

  test "an unknown origin is refused" do
    record = build_connector
    record.origin = "robot"

    assert_not record.valid?
    assert record.errors[:origin].any?
  end

  test "a proposed row saves disabled and unreviewed whatever enabled it was given" do
    record = build_connector(origin: "builder", reviewed_at: nil, enabled: false)
    record.enabled = true

    assert record.save, record.errors.full_messages.to_sentence
    assert_equal false, record.reload.enabled # rubocop:disable Minitest/RefuteFalse
    assert_nil record.reviewed_at
    assert_equal "waiting", record.review_state
    assert_includes ApiConnector.awaiting_review, record
  end

  test "an update cannot enable an unreviewed row" do
    record = build_connector(origin: "builder", reviewed_at: nil, enabled: false).tap(&:save!)

    assert_not record.update(enabled: true)
    assert_includes record.errors[:enabled], "needs a review before it can be enabled"
    assert_equal false, record.reload.enabled # rubocop:disable Minitest/RefuteFalse
  end

  test "a rejected row leaves the review queue and cannot be enabled" do
    record = build_connector(origin: "builder", reviewed_at: nil, enabled: false).tap(&:save!)
    record.update!(rejected_at: Time.current)

    assert_equal "rejected", record.review_state
    assert_not_includes ApiConnector.awaiting_review, record
    record.assign_attributes(enabled: true, reviewed_at: Time.current)
    assert_not record.valid?
  end

  include PackageProvenanceAssertions

  def record_project = @project

  def provenance_record(**attrs) = create(:api_connector, scope: @project, **attrs)

  test "a rate_limit outside its ranges or with an unknown key is invalid" do
    [ { "requests" => 0, "per_seconds" => 60 }, { "requests" => 5, "per_seconds" => 100_000 },
      { "requests" => 5, "per_seconds" => 60, "burst" => 2 }, { "requests" => 5 },
      { "requests" => 5, "per_seconds" => 60, "concurrency" => 101 } ].each do |limit|
      connector = build_connector(rate_limit: limit)

      assert_not connector.valid?, limit.inspect
      assert connector.errors[:rate_limit].any?
    end
    assert build_connector(rate_limit: { "requests" => 10_000, "per_seconds" => 86_400, "concurrency" => 100 }).valid?
    assert build_connector(rate_limit: nil).valid?
  end
end
