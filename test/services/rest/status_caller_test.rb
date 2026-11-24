# frozen_string_literal: true

require "test_helper"

class Rest::StatusCallerTest < ActiveSupport::TestCase
  ASYNC = {
    "handle" => { "body_path" => "id" },
    "status" => { "path" => "/jobs/{handle}", "state_path" => "status", "done_values" => [ "ok" ], "failed_values" => [ "bad" ] },
    "result" => { "result_path" => "out" },
    "deadline_seconds" => 600
  }.freeze

  setup do
    resolve_hosts_publicly!
    @project = create(:project, :standalone)
    create(:config_item, scope: @project, name: "API_KEY", item_type: :secret, value: "tok-SECRET-123456789")
    @connector = create(:api_connector, scope: @project, base_url: "https://api.example.com/v1", auth_type: "bearer",
                                        auth_config: { "config_item_name" => "API_KEY" })
    @operation = create(:api_operation, api_connector: @connector, name: "generate", http_method: "POST", path: "/images",
                                        effect: "write", async_config: ASYNC)
  end

  def poll(handle = "job-1", **) = Rest::StatusCaller.call(api_operation: @operation, handle: handle, project: @project, **)

  test "reads the status with a GET, the connector's own auth and the handle in the path" do
    stub = stub_request(:get, "https://api.example.com/v1/jobs/job-1").with(headers: { "Authorization" => "Bearer tok-SECRET-123456789" })
                                                                      .to_return(status: 200, body: { status: "ok" }.to_json,
                                                                                 headers: { "Content-Type" => "application/json" })

    result = poll

    assert_requested stub
    assert_equal [ true, { "status" => "ok" } ], [ result.ok?, result.structured ]
    assert_equal "generate", @operation.reload.name
    assert_equal "POST", @operation.http_method
  end

  test "an unusable handle or a missing status path raises before any request" do
    [ "../admin", "a/b", "a?b", "a#b", "%2e%2e", "", nil ].each do |handle|
      assert_raises(ArgumentError, handle.inspect) { poll(handle) }
    end
    @operation.update_column(:async_config, { "status" => {} })

    assert_raises(ArgumentError) { poll }
    assert_not_requested :get, %r{.}
  end

  test "a redirect is not followed and fails" do
    stub_request(:get, "https://api.example.com/v1/jobs/job-1").to_return(status: 302, headers: { "Location" => "https://evil.example/x" })

    result = poll

    assert_not_predicate result, :ok?
    assert_equal 302, result.status
    assert_not_requested :get, "https://evil.example/x"
  end

  test "the credential is redacted from an error" do
    stub_request(:get, "https://api.example.com/v1/jobs/job-1").to_return(status: 400, body: "bad tok-SECRET-123456789")

    assert_no_match(/tok-SECRET/, poll.error)
  end

  test "a drip-feeding answer stops at the deadline" do
    stub_request(:get, "https://api.example.com/v1/jobs/job-1").to_timeout

    result = poll(deadline: 5)

    assert_not_predicate result, :ok?
    assert_not_predicate result, :unknown?
  end
end
