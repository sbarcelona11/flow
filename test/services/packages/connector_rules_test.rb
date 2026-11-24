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
