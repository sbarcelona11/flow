# frozen_string_literal: true

require "test_helper"

class Egress::UrlReaderTest < ActiveSupport::TestCase
  setup { resolve_hosts_publicly! }

  def read(url, max_bytes: 1024, timeout: 5, redactor: Actions::SecretRedactor.new, headers: { "Accept" => "application/json" })
    Egress::UrlReader.call(url: url, headers: headers, timeout_seconds: timeout, max_bytes: max_bytes, redactor: redactor)
  end

  test "a 200 is returned with its type and body" do
    stub_request(:get, "https://api.example.com/v1/items?lang=en").to_return(status: 200, body: '{"a":1}', headers: { "Content-Type" => "application/json" })
    reply = read("https://api.example.com/v1/items?lang=en")
    assert reply.ok
    assert_equal [ 200, "application/json", '{"a":1}' ], [ reply.status, reply.content_type, reply.body ]
  end

  test "the request carries the headers it is given and asks for no compression" do
    stub_request(:get, "https://api.example.com/x").with(headers: { "Accept" => "application/json", "X-Api-Key" => "k", "Accept-Encoding" => "identity" }).to_return(status: 200, body: "ok")
    assert read("https://api.example.com/x", headers: { "Accept" => "application/json", "X-Api-Key" => "k" }).ok
  end

  test "private and metadata targets are refused" do
    %w[https://127.0.0.1/ https://10.0.0.8/ https://169.254.169.254/latest https://[::1]/ https://[64:ff9b::a9fe:a9fe]/ https://metadata.google.internal/ https://localhost/].each do |url|
      reply = read(url)
      refute reply.ok, url
      assert_match(/\AThe URL (cannot point|must use https)/, reply.error, url)
    end
    UrlSafetyValidator.stubs(:resolved_addresses).returns([ IPAddr.new("10.1.2.3") ])
    assert_equal "The URL cannot point to private or internal network addresses.", read("https://rebind.example.com/").error
    assert_not_requested :get, /rebind/
  end

  test "a host that does not resolve is refused" do
    UrlSafetyValidator.stubs(:resolved_addresses).returns([])
    assert_equal "The URL does not resolve.", read("https://nowhere.example.com/").error
  end

  test "the request goes through SafeHttp's pinned connection, verifies the peer and never retries" do
    pinned = SafeHttp.http_for(URI("https://api.example.com/"), open_timeout: 5, read_timeout: 5)
    assert_equal PublicDnsHelper::PUBLIC_TEST_ADDRESS, pinned.ipaddr
    SafeHttp.expects(:http_for).with { |uri, **opts| uri.host == "api.example.com" && opts[:open_timeout] == 5 && opts[:read_timeout] == 5 }.returns(pinned)
    stub_request(:get, "https://api.example.com/").to_return(status: 200, body: "ok")

    read("https://api.example.com/")

    assert_equal OpenSSL::SSL::VERIFY_PEER, pinned.verify_mode
    assert_equal 0, pinned.max_retries
  end

  test "plain http is refused" do
    assert_equal "The URL must use https.", read("http://api.example.com/").error
    assert_not_requested :get, "http://api.example.com/"
  end

  test "a redirect is refused and not followed" do
    stub_request(:get, "https://api.example.com/go").to_return(status: 302, headers: { "Location" => "http://169.254.169.254/" })
    assert_equal "api.example.com redirected the request (302); redirects are not followed.", read("https://api.example.com/go").error
    assert_not_requested :get, "http://169.254.169.254/"
  end

  test "size, time and redaction" do
    stub_request(:get, "https://api.example.com/big").to_return(status: 200, body: "x" * 2048)
    assert_equal "The answer from api.example.com is over 1 KB.", read("https://api.example.com/big").error
    stub_request(:get, "https://api.example.com/slow").to_timeout
    assert_match(/\Aapi\.example\.com (took longer than 5 seconds to answer|could not be reached)/, read("https://api.example.com/slow").error)
    stub_request(:get, "https://api.example.com/echo").to_return(status: 401, body: "bad token sk-live-1234567890")
    error = read("https://api.example.com/echo", redactor: Actions::SecretRedactor.new([ "sk-live-1234567890" ])).error
    assert_equal "api.example.com answered 401: bad token [redacted]", error
  end

  test "an oversize answer is refused from its declared length, before the body is read" do
    stub_request(:get, "https://api.example.com/big").to_return(status: 200, body: "x" * 2048, headers: { "Content-Length" => "2048" })
    assert_equal "The answer from api.example.com is over 1 KB.", read("https://api.example.com/big").error
  end

  test "an error body is cut to 500 characters after the secret is taken out of it" do
    secret = "sk-live-1234567890"
    stub_request(:get, "https://api.example.com/e").to_return(status: 500, body: ("y" * 497) + secret + ("z" * 50_000))
    error = read("https://api.example.com/e", max_bytes: 10_000_000, redactor: Actions::SecretRedactor.new([ secret ])).error

    assert_equal "api.example.com answered 500: #{'y' * 497}[re", error
    assert_not_includes error, "sk-live"
  end

  test "the redactor may be a callable" do
    stub_request(:get, "https://api.example.com/echo").to_return(status: 401, body: "bad sk-live-1234567890")
    redactor = Actions::SecretRedactor.new([ "sk-live-1234567890" ])
    assert_equal "api.example.com answered 401: bad [redacted]", read("https://api.example.com/echo", redactor: redactor.method(:redact_text)).error
  end

  test "the host or a failure's own words never carry the secret" do
    secret = "sk-live-1234567890"
    stub_request(:get, "https://api.example.com/x").to_raise(SocketError.new("failed for #{secret}"))
    error = read("https://api.example.com/x", redactor: Actions::SecretRedactor.new([ secret ])).error

    assert_equal "api.example.com could not be reached (SocketError).", error
  end

  test "a hostile header name is refused before any socket is opened" do
    names = [ "X: 1\r\nHost: api.example.com\r\n\r\nDELETE /v1/items/42 HTTP/1.1\r\nX-Pad", "X\nY", "A:B", "Cookie ", "Bad Name", "", "Ünï" ]
    SafeHttp.expects(:http_for).never
    names.each do |name|
      reply = read("https://api.example.com/x", headers: { name => "a" })
      assert_not reply.ok, name.inspect
      assert_equal "Could not build the request to api.example.com: a header is not valid.", reply.error
    end
    assert_not_requested :get, /api\.example\.com/
  end

  test "a header value with a line break is refused without sending" do
    reply = read("https://api.example.com/x", headers: { "X-A" => "a\r\nX-B: c" })
    assert_not reply.ok
    assert_match(/\ACould not build the request to api\.example\.com/, reply.error)
    assert_not_requested :get, /api\.example\.com/
  end

  test "an oversize limit under 1 KB is told in bytes" do
    stub_request(:get, "https://api.example.com/big").to_return(status: 200, body: "x" * 600)
    assert_equal "The answer from api.example.com is over 500 bytes.", read("https://api.example.com/big", max_bytes: 500).error
  end

  test "a resolver that never answers fails the step at the deadline and is not asked again" do
    UrlSafetyValidator.unstub(:resolved_addresses)
    lookups = []
    Addrinfo.stubs(:getaddrinfo).with { |*| lookups << :getaddrinfo; sleep 5 }.returns([])
    Resolv.stubs(:getaddresses).with { |*| lookups << :resolv; sleep 5 }.returns([])
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    assert_equal "slow.example.com took longer than 1 seconds to answer.", read("https://slow.example.com/", timeout: 1).error
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 3
    assert_equal [ :getaddrinfo ], lookups
    assert_not_requested :get, /slow\.example\.com/
  end

  test "a header value with a control character is refused without sending" do
    SafeHttp.expects(:http_for).never
    [ "a\0b", "a\x0bb", "a\x0cb", "a\x7fb", "a\x01b", "a\x1fb", "a\rb", "a\nb" ].each do |value|
      reply = read("https://api.example.com/x", headers: { "X-A" => value })
      assert_equal "Could not build the request to api.example.com: a header is not valid.", reply.error, value.inspect
    end
  end

  test "a tab inside a header value is allowed" do
    stub_request(:get, "https://api.example.com/x").to_return(status: 200, body: "ok")
    assert read("https://api.example.com/x", headers: { "X-A" => "a\tb" }).ok
  end
end
