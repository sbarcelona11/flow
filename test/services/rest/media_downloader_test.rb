# frozen_string_literal: true

require "test_helper"

class Rest::MediaDownloaderTest < ActiveSupport::TestCase
  PNG_BYTES = Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==").freeze
  URL = "https://files.acme-cdn.com/a.png?sig=SECRET-SIG"

  setup do
    resolve_hosts_publicly!
    project = create(:project, :standalone)
    @connector = create(:api_connector, scope: project, base_url: "https://api.example.com/v1")
    @config = {
      "result" => { "result_url_path" => "url", "content_types" => [ "image/png" ] },
      "result_hosts" => [ "files.acme-cdn.com" ],
      "deadline_seconds" => 600
    }
  end

  def download(url = URL, config: @config) = Rest::MediaDownloader.call(url: url, connector: @connector, async_config: config)

  def stub_file(status: 200, body: PNG_BYTES, headers: { "Content-Type" => "image/png" })
    stub_request(:get, %r{\Ahttps://files\.acme-cdn\.com/a\.png}).to_return(status: status, body: body, headers: headers)
  end

  test "the file is refused when it is unusable" do
    cases = {
      "a host the connector did not declare" => -> { download("https://other.example.com/a.png") },
      "a suffix of a declared host" => -> { download("https://evil.files.acme-cdn.com/a.png") },
      "plain http" => -> { download("http://files.acme-cdn.com/a.png") },
      "a missing URL" => -> { download(nil) },
      "a non-default port" => -> { download("https://files.acme-cdn.com:8443/a.png") },
      "embedded credentials" => -> { download("https://user:pw@files.acme-cdn.com/a.png") },
      "a redirect" => -> { stub_file(status: 302, headers: { "Location" => "https://files.acme-cdn.com/b.png" }); download },
      "an error status" => -> { stub_file(status: 404, body: "gone"); download },
      "an HTML page where an image was declared" => -> { stub_file(body: "<html>", headers: { "Content-Type" => "text/html" }); download },
      "an image that sniffs as HTML" => -> { stub_file(body: "<html><script>", headers: { "Content-Type" => "image/png" }); download },
      "a file over the cap" => -> { stub_file(body: "x" * 2_048); download(config: @config.deep_merge("result" => { "max_bytes" => 1_024 })) }
    }
    cases.each do |label, run|
      WebMock.reset!
      result = run.call

      assert_equal false, result.ok, label # rubocop:disable Minitest/RefuteFalse
      assert_predicate result.error, :present?, label
      assert_nil result.file, label
      assert_not_includes result.error, "SECRET-SIG", label
    end
    assert_not_requested :get, "https://files.acme-cdn.com:8443/a.png"
  end

  test "a declared result host is fetched without the connector's credentials" do
    stub = stub_file

    result = download

    assert result.ok
    assert_requested stub
    assert_equal [ "image/png", PNG_BYTES.bytesize, PNG_BYTES ], [ result.content_type, result.bytes, result.file.read ]
    assert_not_requested :get, %r{files\.acme-cdn\.com}, headers: { "Authorization" => /.+/ }
  end

  test "the connector's own host needs no declaration" do
    stub_request(:get, "https://api.example.com/out/a.png").to_return(body: PNG_BYTES, headers: { "Content-Type" => "image/png; charset=binary" })

    assert download("https://api.example.com/out/a.png", config: @config.except("result_hosts")).ok
  end

  test "a row with an unusable max_bytes falls back to the platform default and never raises" do
    stub_file

    [ nil, "abc", -5, 0, 10**15 ].each do |value|
      assert download(config: @config.deep_merge("result" => { "max_bytes" => value })).ok, value.inspect
    end
  end

  test "an octet-stream sniff is accepted for a declared type" do
    stub_file(body: "\x00\x01\x02binary-ish".b)

    assert download.ok
  end

  test "a host that resolves to a private address is refused and never dialed" do
    UrlSafetyValidator.stubs(:resolved_addresses).returns([ IPAddr.new("10.0.0.5") ])
    stub = stub_file

    result = download

    assert_equal false, result.ok # rubocop:disable Minitest/RefuteFalse
    assert_not_requested stub
  end

  test "a malformed response or a corrupt gzip body is a refusal, not a raise" do
    stub_request(:get, %r{files\.acme-cdn\.com}).to_raise(Net::HTTPBadResponse)

    bad = download

    assert_equal false, bad.ok # rubocop:disable Minitest/RefuteFalse
    assert_predicate bad.error, :present?

    stub_request(:get, %r{files\.acme-cdn\.com}).to_raise(Zlib::DataError)

    corrupt = download

    assert_equal false, corrupt.ok # rubocop:disable Minitest/RefuteFalse
    assert_nil corrupt.file
    assert_not_includes corrupt.error, "SECRET-SIG"
  end

  test "a malformed header is a refusal, not a raise" do
    stub_request(:get, %r{files\.acme-cdn\.com}).to_raise(Net::HTTPHeaderSyntaxError)

    result = download

    assert_equal false, result.ok # rubocop:disable Minitest/RefuteFalse
    assert_nil result.file
    assert_not_includes result.error, "SECRET-SIG"
  end

  test "a provider's long content type is truncated in the error" do
    stub_file(body: "x", headers: { "Content-Type" => "text/#{'a' * 500}" })

    assert_includes download.error, "sent text/#{'a' * 95},"
    assert_not_includes download.error, "a" * 96
  end

  test "a network error is a refusal, not a raise" do
    stub_request(:get, %r{files\.acme-cdn\.com}).to_timeout

    result = download

    assert_equal false, result.ok # rubocop:disable Minitest/RefuteFalse
    assert_not_includes result.error, "SECRET-SIG"
  end
end
