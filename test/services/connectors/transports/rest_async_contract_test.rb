# frozen_string_literal: true

require "test_helper"

class Connectors::Transports::RestAsyncContractTest < ActiveSupport::TestCase
  include Connectors::TransportContract

  BASE = "https://api.example.com/v1"
  SECRET = "k-secret-1-pxk_live_7Hq2ZtR9mWb4Nc8VxL1aPe6Ks3Dy5Fg0Ju"
  JSON_HEADERS = { "Content-Type" => "application/json" }.freeze

  setup do
    resolve_hosts_publicly!
    @project = create(:project, :standalone)
    create(:config_item, scope: @project, name: "API_KEY", item_type: :secret, value: SECRET)
    @connector = create(:api_connector, scope: @project, name: "Images", base_url: BASE, auth_type: "bearer",
                                        auth_config: { "config_item_name" => "API_KEY" })
    @api_operation = create(:api_operation, api_connector: @connector, name: "generate", http_method: "POST",
                                            path: "/images", effect: "write", description: "Make an image",
                                            async_config: {
                                              "handle" => { "body_path" => "id" },
                                              "status" => { "path" => "/jobs/{handle}", "state_path" => "status",
                                                            "done_values" => [ "succeeded" ], "failed_values" => [ "failed" ],
                                                            "error_path" => "error.message" },
                                              "result" => { "result_url_path" => "output.url", "content_types" => [ "image/png" ] },
                                              "result_hosts" => [ "files.example.com" ],
                                              "deadline_seconds" => 600
                                            })
  end

  def transport = @transport ||= Connectors::Registry.fetch(:rest).new
  def connection = @api_operation
  def operation = transport.operations(@api_operation).first
  def context = Connectors::Context.new(project: @project, user: nil, step_run_id: 1, run_id: 2)
  def secret = SECRET
  def backend_calls = WebMock::RequestRegistry.instance.times_executed(WebMock::RequestPattern.new(:post, "#{BASE}/images"))

  def contract_port_handle
    { "project_id" => @project.id, "kind_config" => { "api_operation_id" => @api_operation.id }, "handle" => "job-1" }
  end

  def stub_backend(outcome)
    stub = stub_request(:post, "#{BASE}/images")
    case outcome
    when :success then stub.to_return(status: 202, body: { "id" => "job-1" }.to_json, headers: JSON_HEADERS)
    when :known_failure then stub.to_return(status: 422, body: "invalid")
    when :unknown_after_send then stub.to_return(status: 503, body: "unavailable")
    when :timeout_before_send then stub.to_raise(Net::OpenTimeout)
    when :oversize then stub.to_return(status: 200, body: "x" * (Step::ACTION_OUTPUT_MAX_BYTES + 1))
    when :secret_echo_structured
      stub.to_return(status: 200, body: { SECRET => 1, "nested" => [ { "token" => SECRET } ] }.to_json, headers: JSON_HEADERS)
    when :secret_echo then stub.to_return(status: 200, body: "you sent #{SECRET}", headers: { "Content-Type" => "text/plain" })
    end
  end

  def stub_status(outcome)
    stub = stub_request(:get, "#{BASE}/jobs/job-1")
    case outcome
    when :running then stub.to_return(status: 200, body: { "status" => "running" }.to_json, headers: JSON_HEADERS)
    when :done
      stub.to_return(status: 200, body: { "status" => "succeeded", "output" => { "url" => "https://files.example.com/a.png" } }.to_json,
                     headers: JSON_HEADERS)
    when :failed then stub.to_return(status: 200, body: { "status" => "failed", "error" => { "message" => "bad prompt" } }.to_json,
                                     headers: JSON_HEADERS)
    when :transient then stub.to_return(status: 503, body: "busy")
    when :client_error then stub.to_return(status: 404, body: "gone")
    when :secret_echo
      stub.to_return(status: 200, body: { "status" => "failed", "error" => { "message" => "you sent #{SECRET}" } }.to_json,
                     headers: JSON_HEADERS)
    end
  end
end
