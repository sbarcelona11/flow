# frozen_string_literal: true

require "test_helper"

class Connectors::Transports::HttpRequestContractTest < ActiveSupport::TestCase
  include Connectors::TransportContract

  SECRET = "k-secret-1-pxk_live_7Hq2ZtR9mWb4Nc8VxL1aPe6Ks3Dy5Fg0Ju"
  Reply = Egress::UrlReader::Reply

  setup do
    @project = create(:project, :standalone)
    @item = create(:config_item, scope: @project, name: "API_KEY", item_type: :secret, value: SECRET)
    @project.update!(settings: { "http_allowed_hosts" => [ "api.example.com" ] })
    @backend_calls = 0
  end

  def transport = @transport ||= Connectors::Registry.fetch(:http_request).new
  def connection = @project
  def operation = transport.operations(@project).first
  def secret = SECRET
  def backend_calls = @backend_calls

  def context
    config = { "target" => "http_request", "effect" => "read", "output_name" => "r.txt", "secret_id" => @item.id,
               "arguments" => { "url" => "https://api.example.com/v1" } }
    Connectors::Context.new(project: @project, user: nil, step_run_id: 1, run_id: 2, kind_config: config)
  end

  def contract_arguments = { "url" => "https://api.example.com/v1" }

  def stub_backend(outcome)
    reply =
      case outcome
      when :success then Reply.new(ok: true, status: 200, content_type: "text/plain", body: "ok", error: nil)
      when :known_failure then refused_reply("api.example.com answered 422: invalid")
      when :timeout_before_send then refused_reply("api.example.com took longer than 5 seconds to answer.")
      when :oversize then refused_reply("The answer from api.example.com is over 1 KB.")
      when :secret_echo then Reply.new(ok: true, status: 200, content_type: "text/plain", body: "you sent #{SECRET}", error: nil)
      when :secret_echo_structured
        Reply.new(ok: true, status: 200, content_type: "application/json", body: { SECRET => 1, "nested" => [ { "token" => SECRET } ] }.to_json, error: nil)
      else skip "n/a: a GET read is never unknown"
      end
    Egress::UrlReader.stubs(:call).with { |**_| (@backend_calls += 1).positive? }.returns(reply)
  end

  def refused_reply(message) = Reply.new(ok: false, status: nil, content_type: nil, body: nil, error: message)
end
