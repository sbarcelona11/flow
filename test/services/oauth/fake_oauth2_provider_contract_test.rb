# frozen_string_literal: true

require "test_helper"

# Pins FakeOauth2Provider to RFC 6749 so the tests that sign in through it exercise
# the wire shapes a real provider sends.
class Oauth::FakeOauth2ProviderContractTest < ActiveSupport::TestCase
  TOKEN_URL = "https://auth.example.com/oauth/token"

  setup do
    @provider = FakeOauth2Provider.new(token_url: TOKEN_URL, authorization_url: "https://auth.example.com/oauth/authorize")
    @provider.install!
  end

  def post_token(params, headers = {})
    uri = URI(TOKEN_URL)
    request = Net::HTTP::Post.new(uri, headers)
    request.set_form_data(params)
    Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |http| http.request(request) }
  end

  test "a success follows RFC 6749 5.1" do
    @provider.issue(access_token: "at-1", refresh_token: "rt-1", expires_in: 120, scope: "read write")

    response = post_token("grant_type" => "authorization_code", "code" => "c")

    assert_equal "200", response.code
    assert_equal "application/json", response.content_type
    assert_equal({ "access_token" => "at-1", "token_type" => "Bearer", "expires_in" => 120, "refresh_token" => "rt-1", "scope" => "read write" },
                 JSON.parse(response.body))
  end

  test "a success is marked uncacheable per RFC 6749 5.1" do
    @provider.issue(access_token: "at-1")

    response = post_token("grant_type" => "client_credentials")

    assert_equal [ "no-store", "no-cache" ], [ response["Cache-Control"], response["Pragma"] ]
  end

  test "a request with no response queued is a 400 invalid_request and is still recorded" do
    response = post_token("grant_type" => "refresh_token", "refresh_token" => "rt-0")

    assert_equal [ "400", "invalid_request" ], [ response.code, JSON.parse(response.body)["error"] ]
    assert_equal [ "refresh_token" ], @provider.token_requests.map { |request| request[:grant_type] }
  end

  test "a success omits the refresh token and scope when none is issued" do
    @provider.issue(access_token: "at-1")

    assert_equal({ "access_token" => "at-1", "token_type" => "Bearer", "expires_in" => 3600 }, JSON.parse(post_token("grant_type" => "client_credentials").body))
  end

  test "an error follows 5.2" do
    @provider.reject_next

    response = post_token("grant_type" => "refresh_token")

    assert_equal "400", response.code
    assert_equal "application/json", response.content_type
    assert_equal({ "error" => "invalid_grant" }, JSON.parse(response.body))
  end

  test "an error can carry another status, code or raw body" do
    @provider.reject_next(status: 401, error: "invalid_client")
    @provider.reject_next(status: 500, body: "<html>down</html>")

    first = post_token("grant_type" => "refresh_token")
    second = post_token("grant_type" => "refresh_token")

    assert_equal [ "401", { "error" => "invalid_client" } ], [ first.code, JSON.parse(first.body) ]
    assert_equal [ "500", "<html>down</html>" ], [ second.code, second.body ]
  end

  test "records form params and the Basic header" do
    @provider.issue(access_token: "at-1")
    basic = "Basic #{Base64.strict_encode64('cid:secret')}"

    post_token({ "grant_type" => "refresh_token", "refresh_token" => "rt-0" }, "Authorization" => basic)

    assert_equal [ { grant_type: "refresh_token", params: { "grant_type" => "refresh_token", "refresh_token" => "rt-0" }, authorization: basic } ],
                 @provider.token_requests
  end

  test "records no authorization when the client sent none" do
    @provider.issue(access_token: "at-1")

    post_token("grant_type" => "client_credentials", "client_id" => "cid")

    assert_nil @provider.token_requests.sole[:authorization]
  end

  test "answers requests in the order issued" do
    @provider.issue(access_token: "first")
    @provider.reject_next
    @provider.issue(access_token: "third")

    bodies = 3.times.map { JSON.parse(post_token("grant_type" => "refresh_token").body) }

    assert_equal [ "first", "invalid_grant", "third" ], bodies.map { |body| body["access_token"] || body["error"] }
  end

  test "a redirect answers 302 with a Location" do
    @provider.redirect_next(location: "https://elsewhere.example.com/token")

    response = post_token("grant_type" => "refresh_token")

    assert_equal [ "302", "https://elsewhere.example.com/token" ], [ response.code, response["Location"] ]
  end

  test "authorize_params parses the query of a consent URL" do
    url = "https://auth.example.com/oauth/authorize?response_type=code&client_id=cid&scope=read+write&state=abc"

    assert_equal({ "response_type" => "code", "client_id" => "cid", "scope" => "read write", "state" => "abc" }, @provider.authorize_params(url))
  end
end
