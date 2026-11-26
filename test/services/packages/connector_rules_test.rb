# frozen_string_literal: true

require "test_helper"

class Packages::ConnectorRulesTest < ActiveSupport::TestCase
  Rules = Packages::ConnectorRules

  test "a public https DNS name passes with no lookup" do
    assert_empty Rules.base_url_errors("https://api.example.com/v1")
    assert_empty Rules.base_url_errors("https://api.example.com:8443")
  end

  test "a base_url that is not a plain public https DNS name is refused without resolving anything" do
    [ "http://api.example.com", "https://10.0.0.1", "https://8.8.8.8", "https://127.1", "https://2130706433", "https://0x7f.0.0.1",
      "https://[::1]", "https://[2001:4860:4860::8888]", "https://localhost", "https://api.localhost", "https://metadata.google.internal",
      "https://db.internal", "https://printer.local", "https://intranet", "https://api.example.com.", "https://user:pw@api.example.com",
      "https://api.example.com?x=1", "https://api.example.com#frag", "https://api.example.com/v1/../admin", "https://api.example.com//x",
      "https://api.example.com/%2e%2e/x", "https://exa_mple.com", "https://-bad.example.com", "ftp://api.example.com", "api.example.com",
      "https:///v1", "", nil, "https://#{'a' * 64}.example.com", "https://api.example.com/#{'a' * 3000}" ].each do |url|
      assert_predicate Rules.base_url_errors(url), :any?, "#{url.inspect} should be refused"
    end
  end

  test "a host libc would read as an IPv4 address in hex, octal or decimal labels is refused without resolving it" do
    [ "https://0xa9.0xfe.0xa9.0xfe", "https://169.254.169.0xfe", "https://0251.0376.0251.0376", "https://169.254.43518",
      "https://0XA9.0xFE.0xa9.0xfe", "https://0xa9fea9fe" ].each do |url|
      assert_includes Rules.base_url_errors(url), "must be a DNS name, not an IP address", url
    end
    assert_empty Rules.base_url_errors("https://0xdeadbeef.example.com")
  end

  test "the DNS mode adds the resolver's verdict to the static rules" do
    UrlSafetyValidator.stubs(:errors_for).with("https://api.example.com", require_https: true).returns([ "cannot point to private or internal network addresses" ])

    assert_equal [ "cannot point to private or internal network addresses" ], Rules.base_url_errors("https://api.example.com", dns: true)
    assert_empty Rules.base_url_errors("https://api.example.com", dns: false)
  end

  test "auth_config names the Config Items the auth type reads, and a package may not add keys" do
    assert_empty Rules.auth_config_errors("bearer", { "config_item_name" => "ACME_TOKEN" }, strict: true)
    assert_empty Rules.auth_config_errors("none", {}, strict: true)
    assert_equal [ "config_item_name is required for bearer auth" ], Rules.auth_config_errors("bearer", {})
    assert_equal [ "token is not used by bearer auth" ],
                 Rules.auth_config_errors("bearer", { "config_item_name" => "ACME_TOKEN", "token" => "x" }, strict: true)
    assert_empty Rules.auth_config_errors("bearer", { "config_item_name" => "ACME_TOKEN", "token" => "x" })
    assert_predicate Rules.auth_config_errors("api_key_header", { "config_item_name" => "K", "header_name" => "Host" }), :any?
    assert_equal %w[A B], Rules.secret_names("basic", { "username_item" => "A", "password_item" => "B" })
    assert_equal %w[K], Rules.secret_names("api_key_query", { "config_item_name" => "K", "query_param" => "api_key" })
  end

  OAUTH_CODE = {
    "flow" => "authorization_code", "token_url" => "https://auth.example.com/token",
    "authorization_url" => "https://auth.example.com/authorize?audience=api", "client_id_item" => "CID", "client_secret_item" => "CSECRET",
    "scopes" => %w[read write], "token_auth" => "body", "scope_separator" => " ", "extra_authorize_params" => { "access_type" => "offline" }
  }.freeze
  OAUTH_CLIENT = { "flow" => "client_credentials", "token_url" => "https://auth.example.com/token", "client_id_item" => "CID",
                   "client_secret_item" => "CSECRET" }.freeze

  test "oauth2 settings that are complete pass, in strict mode too" do
    assert_empty Rules.auth_config_errors("oauth2", OAUTH_CODE, strict: true)
    assert_empty Rules.auth_config_errors("oauth2", OAUTH_CLIENT, strict: true)
    assert_empty Rules.auth_config_errors("oauth2", OAUTH_CODE.except("client_secret_item", "scopes", "extra_authorize_params"), strict: true)
  end

  test "oauth2 authorization code needs token and authorization URLs and a client id item" do
    %w[token_url authorization_url client_id_item flow].each do |key|
      assert_includes Rules.auth_config_errors("oauth2", OAUTH_CODE.except(key)), "#{key} is required for oauth2 auth"
    end
    assert_includes Rules.auth_config_errors("oauth2", OAUTH_CODE.merge("flow" => "implicit")), "flow must be authorization_code or client_credentials"
    assert_includes Rules.auth_config_errors("oauth2", OAUTH_CODE.merge("client_id_item" => "not a name")),
                    "client_id_item must name a Config Item (uppercase letters, digits, underscores)"
  end

  test "client credentials refuses authorization_url and extra_authorize_params and needs a client secret item" do
    assert_includes Rules.auth_config_errors("oauth2", OAUTH_CLIENT.merge("authorization_url" => "https://auth.example.com/authorize")),
                    "authorization_url is not used by the client_credentials flow"
    assert_includes Rules.auth_config_errors("oauth2", OAUTH_CLIENT.merge("extra_authorize_params" => { "a" => "b" })),
                    "extra_authorize_params is not used by the client_credentials flow"
    assert_includes Rules.auth_config_errors("oauth2", OAUTH_CLIENT.except("client_secret_item")), "client_secret_item is required for oauth2 auth"
  end

  test "token_auth basic needs a client secret item" do
    assert_includes Rules.auth_config_errors("oauth2", OAUTH_CODE.except("client_secret_item").merge("token_auth" => "basic")),
                    "client_secret_item is required for oauth2 auth"
    assert_includes Rules.auth_config_errors("oauth2", OAUTH_CODE.merge("token_auth" => "header")), "token_auth must be body or basic"
    assert_includes Rules.auth_config_errors("oauth2", OAUTH_CODE.merge("scope_separator" => ";")), "scope_separator must be a space or a comma"
    assert_empty Rules.auth_config_errors("oauth2", OAUTH_CODE.merge("scope_separator" => ","))
  end

  test "scopes must be a list of scope tokens" do
    [ "read write", Array.new(51) { |i| "s#{i}" }, [ "read write" ], [ "a\"b" ], [ "" ], [ 1 ], [ "a" * 201 ] ].each do |scopes|
      assert_includes Rules.auth_config_errors("oauth2", OAUTH_CODE.merge("scopes" => scopes)),
                      "scopes must be a list of up to 50 scope tokens without spaces or quotes", scopes.inspect
    end
    assert_empty Rules.auth_config_errors("oauth2", OAUTH_CODE.merge("scopes" => []))
    assert_empty Rules.auth_config_errors("oauth2", OAUTH_CODE.merge("scopes" => Array.new(50) { |i| "s#{i}" }))
  end

  test "extra_authorize_params refuses reserved names and malformed entries" do
    %w[state redirect_uri response_type client_id scope code_challenge code_challenge_method].each do |name|
      assert_includes Rules.auth_config_errors("oauth2", OAUTH_CODE.merge("extra_authorize_params" => { name => "x" })),
                      "extra_authorize_params can't set #{name}"
    end
    %w[State Redirect_URI CLIENT_ID].each do |name|
      assert_includes Rules.auth_config_errors("oauth2", OAUTH_CODE.merge("extra_authorize_params" => { name => "x" })),
                      "extra_authorize_params can't set #{name}"
    end
    [ { "bad key" => "x" }, { "k" => 1 }, { "k" => "v" * 201 }, (1..11).to_h { |i| [ "k#{i}", "v" ] }, "text" ].each do |params|
      assert_predicate Rules.auth_config_errors("oauth2", OAUTH_CODE.merge("extra_authorize_params" => params)), :any?, params.inspect
    end
  end

  test "strict mode refuses an unknown oauth2 key" do
    assert_includes Rules.auth_config_errors("oauth2", OAUTH_CODE.merge("client_secret" => "x"), strict: true), "client_secret is not used by oauth2 auth"
    assert_empty Rules.auth_config_errors("oauth2", OAUTH_CODE.merge("client_secret" => "x"))
  end

  test "oauth URLs refuse http, IP literals, .internal hosts, userinfo and fragments" do
    assert_empty Rules.oauth_url_errors("https://auth.example.com/oauth/token")
    assert_empty Rules.oauth_url_errors("https://auth.example.com/authorize?audience=api", allow_query: true)
    [ "http://auth.example.com/token", "https://10.0.0.1/token", "https://db.internal/token", "https://u:p@auth.example.com/token",
      "https://auth.example.com/token#x", "https://auth.example.com/token?a=b", "https://localhost/token", "", nil,
      "https://auth.example.com/#{'a' * 3000}" ].each do |url|
      assert_predicate Rules.oauth_url_errors(url), :any?, "#{url.inspect} should be refused"
    end
    assert_predicate Rules.oauth_url_errors("https://auth.example.com/a#x", allow_query: true), :any?
  end

  test "the oauth URL DNS mode adds the resolver's verdict" do
    UrlSafetyValidator.stubs(:errors_for).with("https://auth.example.com/token", require_https: true).returns([ "cannot point to private or internal network addresses" ])

    assert_includes Rules.oauth_url_errors("https://auth.example.com/token", dns: true), "cannot point to private or internal network addresses"
    assert_empty Rules.oauth_url_errors("https://auth.example.com/token")
  end

  test "secret_names lists both client items" do
    assert_equal %w[CID CSECRET], Rules.secret_names("oauth2", OAUTH_CODE)
    assert_equal %w[CID], Rules.secret_names("oauth2", OAUTH_CODE.except("client_secret_item"))
  end

  test "oauth_identity names the origin, the hosts, the sorted scopes, the client id item and the flow" do
    assert_equal({ "origin" => "https://api.example.com", "token_host" => "auth.example.com", "authorization_host" => "login.example.com",
                   "scopes" => %w[read write], "client_id_item" => "CID", "flow" => "authorization_code" },
                 Rules.oauth_identity("oauth2", OAUTH_CODE.merge("authorization_url" => "https://Login.example.com/a", "scopes" => %w[write read]),
                                      "https://api.example.com/v1"))
    assert_nil Rules.oauth_identity("oauth2", OAUTH_CLIENT, "https://api.example.com")["authorization_host"]
    assert_nil Rules.oauth_identity("bearer", { "config_item_name" => "K" }, "https://api.example.com")
  end

  test "oauth_binding adds the client secret item and the token auth to the identity" do
    binding = Rules.oauth_binding("oauth2", OAUTH_CODE.merge("token_auth" => "basic"), "https://api.example.com/v1")

    assert_equal [ "CSECRET", "basic" ], binding.values_at("client_secret_item", "token_auth")
    assert_equal "body", Rules.oauth_binding("oauth2", OAUTH_CODE, "https://api.example.com/v1")["token_auth"]
    assert_nil Rules.oauth_binding("bearer", { "config_item_name" => "K" }, "https://api.example.com")
  end

  test "a package's unit cost and quantity path come together and the path is a dot path" do
    operation = { "name" => "gen", "http_method" => "POST", "path" => "/videos", "effect" => "write", "input_schema" => { "type" => "object" } }

    assert_empty Rules.operation_errors(operation.merge("unit_cost_cents" => 10, "quantity_path" => "body.duration_seconds"))
    assert_equal [ :quantity_path ], Rules.operation_errors(operation.merge("unit_cost_cents" => 10)).map(&:first)
    assert_equal [ :unit_cost_cents ], Rules.operation_errors(operation.merge("quantity_path" => "body.n")).map(&:first)
    assert_predicate Rules.operation_errors(operation.merge("unit_cost_cents" => 10, "quantity_path" => "body..n")), :any?
    assert_predicate Rules.operation_errors(operation.merge("unit_cost_cents" => -1, "quantity_path" => "body.n")), :any?
  end

  test "default headers refuse credentials, transport headers and multi-line values" do
    assert_empty Rules.default_header_errors({ "X-Client" => "aixle" })
    [ "Authorization", "Cookie", "X-Api-Key", "Host" ].each { |name| assert_predicate Rules.default_header_errors({ name => "v" }), :any?, name }
    assert_predicate Rules.default_header_errors({ "X-A" => "a\nb" }), :any?
    assert_predicate Rules.default_header_errors("x"), :any?
  end

  test "an operation is checked as the model checks it, and a package's input schema also for patterns and keywords" do
    operation = { "name" => "list", "http_method" => "GET", "path" => "/items", "effect" => "read", "input_schema" => { "type" => "object" } }

    assert_empty Rules.operation_errors(operation)
    assert_includes Rules.operation_errors(operation.merge("http_method" => "POST", "effect" => "read")).map(&:last),
                    "can't be lower than write for a POST operation"
    assert_predicate Rules.operation_errors(operation.merge("path" => "/a/../b")), :any?
    assert_predicate Rules.operation_errors(operation.merge("path" => "/a/{id}")), :any?
    assert_predicate Rules.operation_errors(operation.merge("cost_cents" => 1.5)), :any?
    assert_predicate Rules.operation_errors(operation.merge("cost_cents" => Budgets::MAX_CENTS + 1)), :any?

    pattern = { "type" => "object", "properties" => { "query" => { "type" => "object", "properties" => { "q" => { "type" => "string", "pattern" => "(a+)\\1$" } } } } }
    assert_predicate Rules.operation_errors(operation.merge("input_schema" => pattern)), :any?
    assert_empty Rules.operation_errors(operation.merge("input_schema" => pattern), strict: false)
    assert_predicate Rules.operation_errors(operation.merge("input_schema" => { "type" => "object", "$id" => "https://evil.example" })), :any?
    assert_predicate Rules.operation_errors(operation.merge("input_schema" => { "type" => "object", "properties" => { "query" => { "type" => "object", "format" => "regex" } } })), :any?
  end
end
