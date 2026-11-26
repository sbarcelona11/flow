# frozen_string_literal: true

require "test_helper"

module Rest
  class OperationCallerTest < ActiveSupport::TestCase
    include SecretLeakAssertions

    BASE = "https://api.example.com/v1"

    setup do
      resolve_hosts_publicly!
      @project = create(:project, :standalone)
      @connector = create(:api_connector, scope: @project, base_url: BASE)
    end

    def operation(verb: "GET", path: "/things/{id}", connector: @connector, effect: nil)
      schema = { "type" => "object",
                 "properties" => { "path" => { "type" => "object", "properties" => { "id" => { "type" => "string" } },
                                               "required" => [ "id" ] } } }
      FactoryBot.build(:api_operation, api_connector: connector, path: path, input_schema: schema,
                                       effect: effect || (verb == "GET" ? "read" : "write")).tap { |op| op.http_method = verb }.tap(&:save!)
    end

    def call(op = operation, arguments: { "path" => { "id" => "7" } })
      OperationCaller.call(operation: op, arguments: arguments, project: @project)
    end

    def stub_thing(verb = :get)
      stub_request(verb, "#{BASE}/things/7")
    end

    def secured_connector
      create(:config_item, scope: @project, name: "API_KEY", item_type: :secret, value: "k-secret-1")
      @connector.update!(auth_type: "api_key_query", auth_config: { "config_item_name" => "API_KEY", "query_param" => "key" })
    end

    def capture_log
      io = StringIO.new
      original = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(io)
      yield
      io.string
    ensure
      Rails.logger = original
    end

    test "a 200 JSON body becomes structured" do
      stub_thing.to_return(status: 200, body: { "id" => 7, "name" => "x" }.to_json,
                           headers: { "Content-Type" => "application/json; charset=utf-8" })

      result = call

      assert_predicate result, :ok?
      assert_equal 200, result.status
      assert_equal({ "id" => 7, "name" => "x" }, result.structured)
      assert_nil result.error
    end

    test "a non-JSON body is returned as text" do
      stub_thing.to_return(status: 200, body: "plain answer", headers: { "Content-Type" => "text/plain" })

      result = call

      assert_predicate result, :ok?
      assert_nil result.structured
      assert_equal "plain answer", result.text
    end

    test "sends the method, headers and body the builder made" do
      create(:config_item, scope: @project, name: "TOKEN", item_type: :secret, value: "tok-1")
      @connector.update!(auth_type: "bearer", auth_config: { "config_item_name" => "TOKEN" })
      stub_thing(:post).to_return(status: 201, body: "")

      result = call(operation(verb: "POST"), arguments: { "path" => { "id" => "7" }, "body" => { "a" => 1 } })

      assert_predicate result, :ok?
      assert_equal [ "TOKEN" ], result.config_item_names
      assert_requested(:post, "#{BASE}/things/7", body: { "a" => 1 }.to_json,
                                                  headers: { "Authorization" => "Bearer tok-1", "Content-Type" => "application/json",
                                                             "Accept-Encoding" => "identity" })
    end

    test "a 404 is a known failure with a redacted body excerpt" do
      secured_connector
      stub_request(:get, "#{BASE}/things/7?key=k-secret-1").to_return(status: 404, body: "no thing for k-secret-1 #{'x' * 1000}")

      result = call

      assert_not result.ok?
      assert_not result.unknown?
      assert_equal 404, result.status
      assert_includes result.error, "no thing for [redacted]"
      assert_operator result.error.length, :<, 700
    end

    test "a total deadline stops a response that keeps arriving, and a GET is not unknown" do
      stub_thing.to_return(status: 200, body: "x" * 100, headers: { "Content-Type" => "text/plain" })

      result = OperationCaller.call(operation: operation, arguments: { "path" => { "id" => "7" } }, project: @project, deadline: 0)

      assert_not result.ok?
      assert_match(/longer than/, result.error)
      assert_not result.unknown?
    end

    test "a server that drips response headers is cut off at the total deadline and the connection is closed" do
      WebMock.allow_net_connect!
      server = TCPServer.new("127.0.0.1", 0)
      closed = Queue.new
      thread = Thread.new do
        client = server.accept
        client.readpartial(4096)
        client.write("HTTP/1.1 200 OK\r\n")
        12.times do |i|
          client.write("X-Drip-#{i}: x\r\n")
          sleep 0.3
        end
        client.write("\r\nbody")
      rescue Errno::EPIPE, Errno::ECONNRESET, IOError
        closed << true
      ensure
        client&.close
      end
      port = server.addr[1]
      SafeHttp.stubs(:http_for).returns(Net::HTTP.new("127.0.0.1", port).tap { |http| http.read_timeout = 30 })

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      result = OperationCaller.call(operation: operation, arguments: { "path" => { "id" => "7" } }, project: @project, deadline: 1)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      assert_not result.ok?
      assert_match(/longer than/, result.error)
      assert_not result.unknown?
      assert_operator elapsed, :<, 2.5, "took #{elapsed.round(1)} s"
      assert_nil result.text
    ensure
      WebMock.disable_net_connect!
      thread&.join(5)
      thread&.kill
      server&.close
    end

    test "a slow resolver counts against the total deadline" do
      UrlSafetyValidator.stubs(:resolved_addresses).with { sleep 4 }.returns([])

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      result = OperationCaller.call(operation: operation, arguments: { "path" => { "id" => "7" } }, project: @project, deadline: 1)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      assert_not result.ok?
      assert_match(/longer than/, result.error)
      assert_operator elapsed, :<, 2.5, "took #{elapsed.round(1)} s"
      assert_not_requested :any, /api\.example\.com/
    end

    test "without a deadline the same response is read" do
      stub_thing.to_return(status: 200, body: "x" * 100, headers: { "Content-Type" => "text/plain" })

      assert_predicate call, :ok?
    end

    test "a 503 is unknown" do
      stub_thing.to_return(status: 503)

      result = call

      assert_not result.ok?
      assert_predicate result, :unknown?
      assert_equal 503, result.status
    end

    test "a 302 on POST is unknown and not followed" do
      stub_thing(:post).to_return(status: 302, headers: { "Location" => "https://evil.example/x" })
      stub_request(:any, /evil\.example/)

      result = call(operation(verb: "POST"))

      assert_not result.ok?
      assert_predicate result, :unknown?
      assert_equal 302, result.status
      assert_not_requested :any, /evil\.example/
    end

    test "a redirect body over the cap is read no further and keeps the redirect classification" do
      huge = "x" * (Step::ACTION_OUTPUT_MAX_BYTES + 1)
      stub_thing(:post).to_return(status: 302, body: huge, headers: { "Location" => "https://evil.example/x" })
      stub_thing.to_return(status: 302, body: huge, headers: { "Location" => "https://evil.example/x" })

      posted = call(operation(verb: "POST"))
      got = call

      assert_not posted.ok?
      assert_predicate posted, :unknown?
      assert_equal 302, posted.status
      assert_not got.ok?
      assert_not got.unknown?
      assert_equal 302, got.status
    end

    test "a 301 on GET is a known failure" do
      stub_thing.to_return(status: 301, headers: { "Location" => "https://evil.example/x" })

      result = call

      assert_not result.ok?
      assert_not result.unknown?
    end

    test "a read timeout after send is unknown" do
      [ Net::ReadTimeout, Errno::ECONNRESET, EOFError, OpenSSL::SSL::SSLError.new("SSL_read: unexpected eof") ].each do |error|
        WebMock.reset!
        stub_thing(:post).to_raise(error)

        result = call(operation(verb: "POST"))

        assert_not result.ok?
        assert_predicate result, :unknown?, error.inspect
        assert_nil result.status
      end
    end

    test "ECONNREFUSED is a known failure" do
      [ Errno::ECONNREFUSED, Net::OpenTimeout, SocketError.new("getaddrinfo: Name or service not known"),
        OpenSSL::SSL::SSLError.new("SSL_connect returned=1 errno=0 state=error: certificate verify failed") ].each do |error|
        WebMock.reset!
        stub_thing(:post).to_raise(error)

        result = call(operation(verb: "POST"))

        assert_not result.ok?
        assert_not result.unknown?, error.inspect
      end
    end

    test "a body over 10 MB fails without reading it all" do
      stub_thing(:post).to_return(status: 200, body: "x" * (Step::ACTION_OUTPUT_MAX_BYTES + 1))

      result = call(operation(verb: "POST"))

      assert_not result.ok?
      assert_predicate result, :unknown?
      assert_match(/10 MB/, result.error)

      WebMock.reset!
      stub_thing.to_return(status: 200, body: "x" * (Step::ACTION_OUTPUT_MAX_BYTES + 1))

      assert_not call.unknown?
    end

    test "no secret appears in error, text or log" do
      secured_connector
      url = "#{BASE}/things/7?key=k-secret-1"
      results = []

      log = capture_log do
        stub_request(:get, url).to_return(status: 200, body: "echo k-secret-1", headers: { "Content-Type" => "text/plain" })
        results << call
        stub_request(:get, url).to_return(status: 500, body: "boom k-secret-1")
        results << call
        stub_request(:get, url).to_raise(StandardError.new("failed at #{url}"))
        results << call
      end

      assert_equal "echo [redacted]", results.first.text
      results.drop(1).each { |result| assert_no_match(/k-secret-1|\?key=/, result.error) }
      assert_no_match(/k-secret-1|\?key=/, log)
      assert_match(%r{GET /things/\{id\}}, log)
    end

    test "refuses a connector whose base URL is no longer safe" do
      @connector.update_column(:base_url, "https://169.254.169.254/latest")

      result = call

      assert_not result.ok?
      assert_not result.unknown?
      assert_not_requested :any, /169\.254/
    end

    test "refuses an operation of another project" do
      other = create(:api_connector, scope: create(:project, :standalone), base_url: BASE)

      result = call(operation(connector: other))

      assert_not result.ok?
      assert_not result.unknown?
      assert_not_requested :any, /api\.example\.com/
    end

    test "an invalid path argument is a known failure that sends nothing" do
      result = call(arguments: { "path" => { "id" => ".." } })

      assert_not result.ok?
      assert_not result.unknown?
      assert_not_requested :any, /api\.example\.com/
    end

    test "a header value with a line break is a known failure that sends nothing" do
      create(:config_item, scope: @project, name: "API_KEY", item_type: :secret, value: "k-1\r\nX-Injected: 1")
      @connector.update!(auth_type: "api_key_header", auth_config: { "config_item_name" => "API_KEY", "header_name" => "X-Api-Key" })

      result = call(operation(verb: "POST"))

      assert_not result.ok?
      assert_not result.unknown?
      assert_no_match(/X-Injected/, result.error)
      assert_not_requested :any, /api\.example\.com/
    end

    test "a header value with a line break never puts the value in the error" do
      [ "a&b\r\nc", "ab\#{cd}\r\nX", "s\e\r\nX" ].each_with_index do |value, index|
        name = "API_KEY_#{index}"
        create(:config_item, scope: @project, name: name, item_type: :secret, value: value)
        @connector.update!(auth_type: "api_key_header", auth_config: { "config_item_name" => name, "header_name" => "X-Api-Key" })

        result = call(operation(verb: "POST", path: "/things/{id}"))

        assert_equal "Could not build POST /things/{id}: a header value contains a line break.", result.error
        assert_not_includes result.error, value.lines.first.chomp
      end
    end

    test "an auth header saved under a reserved name is a known failure that sends nothing" do
      create(:config_item, scope: @project, name: "API_KEY", item_type: :secret, value: "k-1")
      @connector.update_columns(auth_type: "api_key_header", auth_config: { "config_item_name" => "API_KEY", "header_name" => "Host" })

      result = call

      assert_not result.ok?
      assert_not result.unknown?
      assert_not_includes result.error, "k-1"
      assert_not_requested :any, /api\.example\.com/
    end

    TOKEN_URL = "https://auth.example.com/token"
    LONG_TOKEN = "atk_live_Zm4Qw8Lp2Xc6Vb0Nt3Hy7Ja9Ud5Se1Kf"

    def oauth_connector!
      create(:config_item, scope: @project, name: "CRM_CLIENT_ID", value: "cid-1")
      create(:config_item, scope: @project, name: "CRM_CLIENT_SECRET", item_type: :secret, value: "client-secret-1")
      @connector.update!(auth_type: "oauth2",
                         auth_config: { "flow" => "client_credentials", "token_url" => TOKEN_URL,
                                        "client_id_item" => "CRM_CLIENT_ID", "client_secret_item" => "CRM_CLIENT_SECRET" })
      @provider = FakeOauth2Provider.new(token_url: TOKEN_URL).install!
    end

    test "a read that gets 401 refreshes once and retries once" do
      oauth_connector!
      @provider.issue(access_token: "at-1")
      @provider.issue(access_token: "at-2")
      stub_request(:get, "#{BASE}/things/7").with(headers: { "Authorization" => "Bearer at-1" }).to_return(status: 401, body: "{}")
      stub_request(:get, "#{BASE}/things/7").with(headers: { "Authorization" => "Bearer at-2" })
                                            .to_return(status: 200, body: { "id" => 7 }.to_json, headers: { "Content-Type" => "application/json" })

      result = call

      assert_predicate result, :ok?
      assert_equal({ "id" => 7 }, result.structured)
      assert_requested(:get, "#{BASE}/things/7", times: 2)
      assert_equal 2, @provider.token_requests.size
    end

    test "a read that gets 401 twice fails after one retry" do
      oauth_connector!
      @provider.issue(access_token: "at-1")
      @provider.issue(access_token: "at-2")
      stub_thing.to_return(status: 401, body: "{}")

      result = call

      assert_not result.ok?
      assert_equal 401, result.status
      assert_requested(:get, "#{BASE}/things/7", times: 2)
      assert_equal 2, @provider.token_requests.size
    end

    test "a write that gets 401 is not retried" do
      oauth_connector!
      @provider.issue(access_token: "at-1")
      stub_thing(:post).to_return(status: 401, body: "{}")

      result = call(operation(verb: "POST", path: "/things/{id}", effect: "write"))

      assert_not result.ok?
      assert_equal 401, result.status
      assert_requested(:post, "#{BASE}/things/7", times: 1)
      assert_equal 1, @provider.token_requests.size
    end

    test "a token within ten minutes of expiry is refreshed before a write is sent" do
      oauth_connector!
      @provider.issue(access_token: "at-1", expires_in: 300)
      @provider.issue(access_token: "at-2")
      Rest::OauthTokens.access_token(@connector, skew: 0.seconds)
      stub_request(:post, "#{BASE}/things/7").with(headers: { "Authorization" => "Bearer at-2" }).to_return(status: 200, body: "{}")

      result = call(operation(verb: "POST", path: "/things/{id}", effect: "write"))

      assert_predicate result, :ok?
      assert_requested(:post, "#{BASE}/things/7", headers: { "Authorization" => "Bearer at-2" }, times: 1)
      assert_not_requested(:post, "#{BASE}/things/7", headers: { "Authorization" => "Bearer at-1" })
    end

    test "not connected is a known failure that sends nothing" do
      oauth_connector!
      @connector.update!(auth_config: @connector.auth_config.merge("flow" => "authorization_code",
                                                                    "authorization_url" => "https://auth.example.com/authorize"))

      result = call

      assert_not result.ok?
      assert_not result.unknown?
      assert_includes result.error, @connector.name
      assert_includes result.error, "Connect"
      assert_not_requested :any, /api\.example\.com/
    end

    test "a connector whose client secret is missing is a known failure that sends nothing" do
      oauth_connector!
      @project.config_items.find_by!(name: "CRM_CLIENT_SECRET").destroy!

      result = call

      assert_not result.ok?
      assert_not result.unknown?
      assert_includes result.error, @connector.name
      assert_includes result.error, "CRM_CLIENT_SECRET"
      assert_not_requested :any, /api\.example\.com/
    end

    test "a token the provider refuses is a known failure that points at the client id and secret" do
      oauth_connector!
      @provider.reject_next(status: 401, error: "invalid_client")

      result = call

      assert_not result.ok?
      assert_not result.unknown?
      assert_includes result.error, "client ID and secret"
      assert_not_requested :any, /api\.example\.com/
    end

    test "a read refreshes exactly once even when the new token is short-lived" do
      oauth_connector!
      @provider.issue(access_token: "at-1", expires_in: 300)
      @provider.issue(access_token: "at-2", expires_in: 300)
      stub_request(:get, "#{BASE}/things/7").with(headers: { "Authorization" => "Bearer at-1" }).to_return(status: 401, body: "{}")
      stub_request(:get, "#{BASE}/things/7").with(headers: { "Authorization" => "Bearer at-2" }).to_return(status: 200, body: "{}", headers: { "Content-Type" => "application/json" })

      result = call

      assert_predicate result, :ok?
      assert_equal 2, @provider.token_requests.size
    end

    test "a failed refresh after a 401 is a known failure" do
      oauth_connector!
      @provider.issue(access_token: "at-1")
      @provider.reject_next(status: 500, error: "server_error")
      stub_thing.to_return(status: 401, body: "{}")

      result = call

      assert_not result.ok?
      assert_not result.unknown?
      assert_requested(:get, "#{BASE}/things/7", times: 1)
    end

    test "the retry rebuilds the request through the block it is given" do
      oauth_connector!
      @provider.issue(access_token: "at-1")
      @provider.issue(access_token: "at-2")
      op = operation
      stub_request(:get, "#{BASE}/things/8").with(headers: { "Authorization" => "Bearer at-1" }).to_return(status: 401, body: "{}")
      stub_request(:get, "#{BASE}/things/8").with(headers: { "Authorization" => "Bearer at-2" }).to_return(status: 200, body: "{}")
      caller = OperationCaller.new(operation: op, arguments: { "path" => { "id" => "7" } }, project: @project)
      page = ->(token) { RequestBuilder.build(operation: op, arguments: { "path" => { "id" => "8" } }, connector: @connector, project: @project, access_token: token) }

      status, = caller.perform_with_token_retry(page.call(nil), &page)

      assert_equal 200, status
      assert_not_requested(:get, "#{BASE}/things/7")
    end

    test "a deadline that expires during a token call does not lose the refreshed token" do
      oauth_connector!
      @provider.issue(access_token: "at-slow", delay: 1.5)
      stub_thing.to_return(status: 200, body: "{}", headers: { "Content-Type" => "application/json" })

      result = OperationCaller.call(operation: operation, arguments: { "path" => { "id" => "7" } }, project: @project, deadline: 1)

      assert_predicate result, :ok?
      assert_equal "at-slow", OauthCredential.current_for_connector(@connector).access_token
    end

    test "the token never appears in the error, the text or the log" do
      oauth_connector!
      @provider.issue(access_token: LONG_TOKEN)
      @provider.issue(access_token: "atk_live_second_Qw8Lp2Xc6Vb0Nt3Hy7Ja9Ud5Se1Kf")
      stub_thing.to_return({ status: 401, body: "bad token #{LONG_TOKEN}" },
                           { status: 500, body: "boom Bearer atk_live_second_Qw8Lp2Xc6Vb0Nt3Hy7Ja9Ud5Se1Kf #{LONG_TOKEN}" })
      result = nil

      log = capture_log { result = call }

      assert_not result.ok?
      [ LONG_TOKEN, "atk_live_second_Qw8Lp2Xc6Vb0Nt3Hy7Ja9Ud5Se1Kf" ].each do |token|
        assert_no_secret result.error, token
        assert_no_secret result.text.to_s, token
        assert_no_secret log, token
      end
    end

    test "hands back a redactor for the secrets it sent" do
      secured_connector
      stub_request(:get, "#{BASE}/things/7?key=k-secret-1").to_return(status: 204)

      assert_equal "near [redacted]", call.redactor.call("near k-secret-1")
    end
  end
end
