# frozen_string_literal: true

require "test_helper"

class Egress::RequestCheckTest < ActiveSupport::TestCase
  URL_MESSAGE = "url must start with https:// and a host name, before any {{…}} value"

  setup do
    @project = create(:project, :standalone)
    @secret = create(:config_item, scope: @project, name: "API_KEY", item_type: :secret, value: "sk-live-1234567890")
  end

  def config(**overrides)
    { "target" => "http_request", "method" => "GET", "timeout_seconds" => 30, "max_bytes" => 1_048_576,
      "arguments" => { "url" => "https://api.example.com/v1/items" } }.merge(overrides.stringify_keys)
  end

  def shape(**overrides) = Egress::RequestCheck.shape_errors(config(**overrides))

  test "a plain GET passes" do
    assert_empty shape
    assert_empty shape(arguments: { "url" => "https://api.example.com/v1/{{context:input.id}}", "query" => { "a" => "{{context:input.a}}" },
                                    "headers" => { "Accept" => "application/json" } })
  end

  test "only GET" do
    assert_equal [ "Only GET is supported." ], shape(method: "POST")
  end

  test "the url starts with https and a host before any placeholder" do
    [ "http://api.example.com/", "api.example.com", "https://", "https:///x", "https://{{context:input.host}}/", "{{context:input.url}}",
      "https://user@api.example.com/", "https://[::1]/", "https://api.example.com@evil.example/", "", nil, 5 ].each do |url|
      assert_equal [ URL_MESSAGE ], shape(arguments: { "url" => url }), url.inspect
    end
    assert_equal [ URL_MESSAGE ], shape(arguments: {})
    assert_empty shape(arguments: { "url" => "https://api.example.com:8443{{context:input.path}}" })
  end

  test "query and headers take at most 20 entries of text each" do
    message = "query and headers take at most 20 entries of text each"
    url = "https://api.example.com/"
    assert_equal [ message ], shape(arguments: { "url" => url, "query" => (1..21).to_h { |i| [ "k#{i}", "v" ] } })
    assert_equal [ message ], shape(arguments: { "url" => url, "headers" => (1..21).to_h { |i| [ "H#{i}", "v" ] } })
    assert_equal [ message ], shape(arguments: { "url" => url, "query" => { "a" => 1 } })
    assert_equal [ message ], shape(arguments: { "url" => url, "query" => [ "a" ] })
    assert_empty shape(arguments: { "url" => url, "query" => (1..20).to_h { |i| [ "k#{i}", "v" ] } })
  end

  test "credentials and framing headers can't be set" do
    %w[Authorization proxy-authorization COOKIE Host content-length Transfer-Encoding Connection].each do |name|
      assert_equal [ "header #{name} can't be set here; use the secret setting for credentials" ],
                   shape(arguments: { "url" => "https://api.example.com/", "headers" => { name => "x" } }), name
    end
  end

  HOSTILE_NAMES = [ "X: 1\r\nHost: api.example.com\r\n\r\nDELETE /v1/items/42 HTTP/1.1\r\nX-Pad", "X\nY", "A:B", "Cookie ", " Cookie", "cookie\t",
                    "Bad Name", "", "x" * 101, "Ünï" ].freeze

  test "a header name must be a plain token" do
    HOSTILE_NAMES.each do |name|
      messages = shape(arguments: { "url" => "https://api.example.com/", "headers" => { name => "x" } })
      assert messages.any?, name.inspect
      assert messages.all? { |m| m.match?(/\Aheader .* (can't be set here; use the secret setting for credentials|is not a valid header name)\z/) }, name.inspect
      assert messages.none? { |m| m.match?(/[\r\n]/) }, "a refusal never echoes a line break"
    end
  end

  test "method overrides, upgrades and proxy headers can't be set either" do
    %w[X-HTTP-Method-Override x-http-method X-Method-Override Upgrade TE Proxy-Connection Proxy-Foo Keep-Alive].each do |name|
      assert_equal [ "header #{name} can't be set here; use the secret setting for credentials" ],
                   shape(arguments: { "url" => "https://api.example.com/", "headers" => { name => "x" } }), name
    end
  end

  test "limits" do
    assert_equal [ "timeout_seconds must be an integer between 1 and 60" ], shape(timeout_seconds: 61)
    assert_equal [ "timeout_seconds must be an integer between 1 and 60" ], shape(timeout_seconds: "5")
    assert_equal [ "max_bytes must be an integer between 1 and 10485760" ], shape(max_bytes: 10_485_761)
    assert_equal [ "max_bytes must be an integer between 1 and 10485760" ], shape(max_bytes: 0)
    assert_empty shape(timeout_seconds: 60, max_bytes: 10_485_760)
  end

  test "the secret header can't be a framing, override or hop-by-hop header" do
    %w[X-HTTP-Method-Override X-Method-Override Upgrade TE Keep-Alive Proxy-Authorization Proxy-Foo Transfer-Encoding Content-Length
       Connection Host Cookie].each do |name|
      assert_equal [ "secret_header must be a header name" ], shape(secret_header: name), name
    end
    [ "Bad\r\nName", "Authorization ", "X: y", "" ].each do |name|
      assert_equal [ "secret_header must be a header name" ], shape(secret_header: name), name.inspect
    end
    assert_empty shape(secret_header: "Authorization")
    assert_empty shape(secret_header: "X-Api-Key")
  end

  test "the secret header and prefix" do
    assert_equal [ "secret_header must be a header name" ], shape(secret_header: "Bad Name")
    assert_equal [ "secret_header must be a header name" ], shape(secret_header: "Content-Length")
    assert_equal [ "secret_prefix must be at most 20 characters" ], shape(secret_prefix: "x" * 21)
    assert_equal [ "secret_prefix can't hold a line break" ], shape(secret_prefix: "Bearer\r\nX: y")
    assert_empty shape(secret_header: "X-Api-Key", secret_prefix: "Token ")
  end

  test "a secret must be a secret config item of this project" do
    other = create(:config_item, scope: create(:project, :standalone), name: "API_KEY", item_type: :secret, value: "sk-other-1234567890")
    plain = create(:config_item, scope: @project, name: "PLAIN", item_type: :variable, value: "v")
    message = "The secret must be a secret Config Item of this project."
    @project.update!(settings: { "http_allowed_hosts" => [ "api.example.com" ] })

    [ other.id, plain.id, 0, "x" ].each do |id|
      assert_equal [ message ], Egress::RequestCheck.errors(@project, config(secret_id: id)), id.inspect
    end
    assert_empty Egress::RequestCheck.errors(@project, config(secret_id: @secret.id))
  end

  test "a secret goes only to a host on the allow-list" do
    message = "api.example.com is not on this project's allowed hosts, so a secret can't be sent to it. Add it in Project settings."

    assert_equal [ message ], Egress::RequestCheck.errors(@project, config(secret_id: @secret.id))
    assert_empty Egress::RequestCheck.errors(@project, config)
    @project.update!(settings: { "http_allowed_hosts" => [ "API.example.com" ] })
    assert_empty Egress::RequestCheck.errors(@project, config(secret_id: @secret.id))
    other = config(secret_id: @secret.id, arguments: { "url" => "https://evil.example/" })
    assert_equal [ "evil.example is not on this project's allowed hosts, so a secret can't be sent to it. Add it in Project settings." ],
                 Egress::RequestCheck.errors(@project, other)
  end

  test "the declared host is the literal prefix's host" do
    assert_equal "api.example.com", Egress::RequestCheck.declared_host("https://API.example.com./v1/{{context:x}}")
    assert_equal "api.exa", Egress::RequestCheck.declared_host("https://api.exa{{context:x}}")
    assert_nil Egress::RequestCheck.declared_host("{{context:x}}")
  end
end
