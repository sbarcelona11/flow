# frozen_string_literal: true

# Canonical fake for an OAuth2 authorization server's token endpoint (docs/testing.md R3).
# Tests that sign in through Oauth::* or Rest::* use this instead of inlining stub_request:
#
#   provider = FakeOauth2Provider.new(token_url: "https://auth.example.com/token")
#   provider.install!
#   provider.issue(access_token: "at-1", refresh_token: "rt-1")
#   provider.reject_next(error: "invalid_grant")
#
# Answers are consumed in the order queued; a request with nothing queued answers
# invalid_request so a test fails loudly instead of hanging on a missing stub.
# Pinned to RFC 6749 5.1/5.2 by test/services/oauth/fake_oauth2_provider_contract_test.rb.
class FakeOauth2Provider
  include WebMock::API

  attr_reader :token_url, :authorization_url, :token_requests

  def initialize(token_url:, authorization_url: nil)
    @token_url = token_url
    @authorization_url = authorization_url
    @responses = []
    @token_requests = []
  end

  def install!
    stub_request(:post, token_url).to_return { |request| respond_to(request) }
    self
  end

  def issue(access_token:, refresh_token: nil, expires_in: 3600, scope: nil, delay: nil)
    body = { access_token: access_token, token_type: "Bearer", expires_in: expires_in, refresh_token: refresh_token, scope: scope }.compact
    @responses << json_response(200, body).merge(headers: { "Content-Type" => "application/json", "Cache-Control" => "no-store", "Pragma" => "no-cache" }, delay: delay)
    self
  end

  def reject_next(status: 400, error: "invalid_grant", body: nil)
    @responses << (body ? { status: status, body: body, headers: { "Content-Type" => "text/html" } } : json_response(status, { error: error }))
    self
  end

  def redirect_next(location:)
    @responses << { status: 302, body: "", headers: { "Location" => location } }
    self
  end

  def authorize_params(url)
    URI.decode_www_form(URI.parse(url).query.to_s).to_h
  end

  private

  def respond_to(request)
    params = URI.decode_www_form(request.body.to_s).to_h
    @token_requests << { grant_type: params["grant_type"], params: params, authorization: request.headers["Authorization"] }
    answer = @responses.shift
    delay = answer&.delete(:delay)
    sleep(delay) if delay
    answer || json_response(400, { error: "invalid_request", error_description: "no response queued" })
  end

  def json_response(status, body)
    { status: status, body: JSON.generate(body), headers: { "Content-Type" => "application/json" } }
  end
end
