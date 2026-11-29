# frozen_string_literal: true

require "test_helper"

class Connectors::Transports::RestTest < ActiveSupport::TestCase
  setup do
    resolve_hosts_publicly!
    @project = create(:project, :standalone)
    @schema = { "type" => "object", "properties" => { "query" => { "type" => "object", "properties" => {} } } }
    @connector = create(:api_connector, scope: @project, name: "Payments")
    @refund = create(:api_operation, api_connector: @connector, name: "refund", http_method: "DELETE", path: "/charges",
                                     effect: "irreversible", description: "Refund a charge", input_schema: @schema)
    @transport = Connectors::Registry.fetch(:rest).new
  end

  test "is registered for the rest_operation target" do
    assert_equal Connectors::Transports::Rest, Connectors::Registry.for_target("rest_operation")
    assert_not @transport.async?
  end

  test "rate_limit is the connector's limit under a key every operation of it shares, or nil" do
    assert_nil @transport.rate_limit(@refund)

    @connector.update!(rate_limit: { "requests" => 5, "per_seconds" => 10, "concurrency" => 2 })

    expected = Connectors::RateLimit.new(key: "api_connector:#{@connector.id}", requests: 5, per_seconds: 10, concurrency: 2)
    assert_equal expected, @transport.rate_limit(@refund.reload)
  end

  test "operations equal what the catalog built" do
    expected = [ Connectors::Operation.new(key: @refund.id.to_s, name: "refund", description: "Refund a charge",
                                           input_schema: @schema, output_schema: nil, base_effect: "irreversible", drifted: false) ]

    assert_equal expected, @transport.operations(@refund)
  end

  test "an operation carries the cost its API operation declares" do
    assert_nil @transport.operations(@refund).first.cost_cents

    @refund.update!(cost_cents: 40)

    assert_equal 40, @transport.operations(@refund).first.cost_cents
  end

  test "lists enabled operations of enabled project connectors, by connector then name" do
    create(:api_operation, api_connector: @connector, name: "disabled_one", enabled: false)
    create(:api_operation, api_connector: create(:api_connector, scope: @project, enabled: false))
    create(:api_operation, api_connector: create(:api_connector))
    other = create(:api_operation, api_connector: create(:api_connector, scope: @project, name: "Accounts"), name: "zeta")

    assert_equal [ other, @refund ], @transport.connections(@project).to_a
    assert_equal @refund, @transport.connection_for({ "api_operation_id" => @refund.id }, @project)
  end

  test "an oauth2 operation with no credential is a target that needs a connection" do
    create(:config_item, scope: @project, name: "CRM_CLIENT_ID", value: "cid-1")
    create(:config_item, :secret, scope: @project, name: "CRM_CLIENT_SECRET", value: "client-secret-1")
    @connector.update!(auth_type: "oauth2", auth_config: { "flow" => "authorization_code", "token_url" => "https://auth.example.com/token",
                                                         "authorization_url" => "https://auth.example.com/authorize",
                                                         "client_id_item" => "CRM_CLIENT_ID", "client_secret_item" => "CRM_CLIENT_SECRET" })
    operation = @transport.operations(@refund.reload).first
    catalog = Actions::Catalog.new(@project)

    assert @transport.needs_connection?(@refund)
    assert catalog.target_for(@transport, @refund, operation).needs_connection
    assert_not catalog.target_for(@transport, create(:api_operation, api_connector: create(:api_connector, scope: @project)), operation).needs_connection
  end

  test "the connection state is read once per connector while a catalog resolves its targets" do
    create(:config_item, scope: @project, name: "CRM_CLIENT_ID", value: "cid-1")
    create(:config_item, :secret, scope: @project, name: "CRM_CLIENT_SECRET", value: "client-secret-1")
    @connector.update!(auth_type: "oauth2", auth_config: { "flow" => "authorization_code", "token_url" => "https://auth.example.com/token",
                                                         "authorization_url" => "https://auth.example.com/authorize",
                                                         "client_id_item" => "CRM_CLIENT_ID", "client_secret_item" => "CRM_CLIENT_SECRET" })
    create(:api_operation, api_connector: @connector, name: "second", http_method: "GET", path: "/second", effect: "read", input_schema: @schema)
    queries = []
    counter = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "oauth_credentials"') }

    targets = ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { Actions::Catalog.new(@project).targets }

    assert_equal [ true, true ], targets.map(&:needs_connection)
    assert_operator queries.size, :<=, 1
  end

  def gone
    Connectors::Operation.new(key: "gone", name: "gone", description: nil, input_schema: nil, output_schema: nil,
                              base_effect: nil, drifted: false)
  end

  test "labels match the action call labels" do
    operation = @transport.operations(@refund).first

    assert_equal "Payments", @transport.owner(@refund)
    assert_equal "DELETE /charges", @transport.target_name(@refund, operation)
    assert_equal "Payments · DELETE /charges", @transport.label(@refund, operation)
    assert_equal "the REST connector · gone", @transport.label(nil, gone)
  end

  test "call delegates to the operation caller and returns a port result" do
    context = Connectors::Context.new(project: @project, user: nil, step_run_id: 1, run_id: 2)
    caller_result = Rest::OperationCaller::Result.new(ok: true, structured: { "ok" => 1 }, status: 200, config_item_names: [])
    Rest::OperationCaller.expects(:call).with(operation: @refund, arguments: { "a" => 1 }, project: @project).returns(caller_result)

    result = @transport.call(connection: @refund, operation: @transport.operations(@refund).first, arguments: { "a" => 1 },
                             context: context)

    assert_kind_of Connectors::Result, result
    assert_equal [ true, { "ok" => 1 }, 200 ], [ result.ok?, result.structured, result.status ]
  end

  test "call passes the file and the charged flag of the caller through unchanged" do
    context = Connectors::Context.new(project: @project, user: nil, step_run_id: 1, run_id: 2)
    file = Connectors::FileResult.new(io: StringIO.new("png"), content_type: "image/png", bytes: 3, provenance: { "ai_generated" => true })
    Rest::OperationCaller.stubs(:call).returns(Rest::OperationCaller::Result.new(ok: true, structured: { "ok" => 1 }, file: file, status: 200))
    result = @transport.call(connection: @refund, operation: @transport.operations(@refund).first, arguments: {}, context: context)
    assert_same file, result.file

    Rest::OperationCaller.stubs(:call).returns(Rest::OperationCaller::Result.new(ok: false, error: "no image", charged: true, status: 200))
    refused = @transport.call(connection: @refund, operation: @transport.operations(@refund).first, arguments: {}, context: context)
    assert_equal [ false, true, nil ], [ refused.ok?, refused.charged, refused.file ]
  end

  test "a JSON body that is not an object or a list comes back as its JSON text" do
    context = Connectors::Context.new(project: @project, user: nil, step_run_id: 1, run_id: 2)
    Rest::OperationCaller.stubs(:call).returns(Rest::OperationCaller::Result.new(ok: true, structured: "done", status: 200,
                                                                                config_item_names: []))

    result = @transport.call(connection: @refund, operation: @transport.operations(@refund).first, arguments: {}, context: context)

    assert_equal '"done"', result.structured
  end

  ASYNC = {
    "handle" => { "body_path" => "id" },
    "status" => { "path" => "/jobs/{handle}", "state_path" => "status", "done_values" => [ "succeeded" ],
                  "failed_values" => [ "failed" ] },
    "result" => { "result_path" => "output" },
    "deadline_seconds" => 600
  }.freeze

  def async_operation(overrides = {})
    @async_operation ||= create(:api_operation, api_connector: @connector, name: "generate", http_method: "POST",
                                                path: "/images", effect: "write", async_config: ASYNC.merge(overrides))
  end

  def async_context(key: nil)
    Connectors::Context.new(project: @project, user: nil, step_run_id: 5, run_id: 2, idempotency_key: key)
  end

  def call_async(key: nil)
    @transport.call(connection: async_operation, operation: @transport.operations(async_operation).first, arguments: {},
                    context: async_context(key: key))
  end

  def submit_returns(body: {}, headers: {})
    stub_request(:post, "https://api.example.com/v1/images")
      .to_return(status: 202, body: body.to_json, headers: { "Content-Type" => "application/json" }.merge(headers))
  end

  def port_handle(handle, operation: async_operation)
    { "project_id" => @project.id, "kind_config" => { "api_operation_id" => operation.id }, "handle" => handle }
  end

  test "an operation without an async section stays synchronous" do
    assert_not @transport.async_for?(@refund)
    assert @transport.uses_action_jobs?
    assert_nil @transport.job_deadline_seconds(@refund)
    assert @transport.async_for?(async_operation)
    assert_equal 600, @transport.job_deadline_seconds(async_operation)
  end

  test "status: 429, 408 and 503 are transient; 404 fails" do
    { 429 => [ "running", true ], 408 => [ "running", true ], 503 => [ "running", true ], 404 => [ "failed", false ] }.each do |code, (state, transient)|
      stub_request(:get, "https://api.example.com/v1/jobs/job-1").to_return(status: code, headers: { "Retry-After" => "30" })
      status = @transport.status(port_handle("job-1"))

      assert_equal [ state, transient ], [ status.state, status.transient ], code
    end
  end

  test "status: a timeout is transient" do
    stub_request(:get, "https://api.example.com/v1/jobs/job-1").to_timeout

    status = @transport.status(port_handle("job-1"))

    assert_equal [ "running", true ], [ status.state, status.transient ]
  end

  test "status: a removed or archived operation fails without a call" do
    handle = port_handle("job-1")
    @connector.archive!

    status = @transport.status(handle)

    assert_equal [ "failed", "The REST operation was removed" ], [ status.state, status.error ]
    assert_not_requested :get, %r{/jobs/}
    assert_equal "failed", @transport.status({ "project_id" => @project.id, "kind_config" => { "api_operation_id" => 0 }, "handle" => "x" }).state
  end

  test "status: a disabled operation is still polled" do
    async_operation.update!(enabled: false)
    stub_request(:get, "https://api.example.com/v1/jobs/job-1").to_return(status: 200, body: { status: "running" }.to_json,
                                                                         headers: { "Content-Type" => "application/json" })

    assert_equal "running", @transport.status(port_handle("job-1")).state
  end

  test "status: an unusable stored handle fails without a call" do
    [ "../admin", "a/b", "", nil, "x" * 201 ].each do |handle|
      assert_equal "failed", @transport.status(port_handle(handle)).state, handle.inspect
    end
    assert_not_requested :get, %r{/jobs/}
  end

  test "status: a row whose async section lost its status path fails closed" do
    operation = async_operation
    operation.update_column(:async_config, { "deadline_seconds" => nil })

    assert_equal "failed", @transport.status(port_handle("job-1", operation: operation)).state
    assert_nil @transport.job_deadline_seconds(operation)
    result = @transport.call(connection: operation, operation: @transport.operations(operation).first, arguments: {},
                             context: async_context)

    assert_not_predicate result, :ok?
    assert_not_predicate result, :unknown?
    assert_not_requested :post, %r{/images}
  end

  test "handles: a number is used as text; a path-like or foreign handle is unknown and never polled" do
    submit_returns(body: { id: 123 })

    assert_equal "123", call_async.structured["handle"]
    [ { id: "../admin" }, { id: "a/b" }, { id: "x" * 5_000 }, { id: ".." }, { id: 1.5 }, { id: { a: 1 } } ].each do |body|
      WebMock.reset!
      submit_returns(body: body)

      assert_predicate call_async, :unknown?, body.inspect
    end
    assert_not_requested :get, %r{/jobs/}
  end

  test "a header handle takes the last segment of a same-host URL and refuses a foreign host" do
    async_operation("handle" => { "header" => "Location" })
    submit_returns(headers: { "Location" => "https://api.example.com/v1/jobs/9" })

    assert_equal "9", call_async.structured["handle"]

    submit_returns(headers: { "Location" => "https://elsewhere.example/jobs/9" })

    assert_predicate call_async, :unknown?
    assert_not_requested :get, %r{/jobs/}
  end

  test "a submit without a handle says so" do
    submit_returns(body: { nothing: 1 })

    result = call_async

    assert_predicate result, :unknown?
    assert_equal "Payments accepted the request but returned no job handle Aixle Flow can use", result.error
  end

  test "the submit carries the idempotency key when declared" do
    async_operation("idempotency_header" => "Idempotency-Key")
    submit_returns(body: { id: "j1" })

    call_async(key: "aixle-step-run-5")

    assert_requested :post, "https://api.example.com/v1/images", headers: { "Idempotency-Key" => "aixle-step-run-5" }
  end

  test "the submit sends no idempotency header when none is declared" do
    submit_returns(body: { id: "j1" })

    call_async(key: "aixle-step-run-5")

    assert_requested :post, "https://api.example.com/v1/images" do |request|
      request.headers.keys.none? { |name| name.casecmp?("Idempotency-Key") }
    end
  end

  test "a submit that may have been received is unknown, never resent" do
    stub_request(:post, "https://api.example.com/v1/images").to_raise(Net::ReadTimeout)

    assert_predicate call_async, :unknown?
    assert_requested :post, "https://api.example.com/v1/images", times: 1
  end

  FILE_ASYNC = {
    "handle" => { "body_path" => "id" },
    "status" => { "path" => "/jobs/{handle}", "state_path" => "status", "done_values" => [ "succeeded" ],
                  "failed_values" => [ "failed" ] },
    "result" => { "result_url_path" => "output.url", "content_types" => [ "image/png" ] },
    "result_hosts" => [ "files.acme-cdn.com" ],
    "deadline_seconds" => 600
  }.freeze
  PNG_BYTES = Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==").freeze

  def stub_status(body)
    stub_request(:get, "https://api.example.com/v1/jobs/job-1")
      .to_return(status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" })
  end

  test "finish of an inline result returns its JSON" do
    stub_status(status: "succeeded", output: { "text" => "hi" })

    result = @transport.finish(port_handle("job-1"))

    assert result.ok?
    assert_equal({ "text" => "hi" }, result.structured)
  end

  test "finish of a file returns a FileResult" do
    async_operation(FILE_ASYNC)
    stub_status(status: "succeeded", output: { url: "https://files.acme-cdn.com/a.png?sig=1" })
    stub_request(:get, "https://files.acme-cdn.com/a.png?sig=1").to_return(body: PNG_BYTES, headers: { "Content-Type" => "image/png" })

    result = @transport.finish(port_handle("job-1"))

    assert result.ok?
    assert_equal [ "image/png", PNG_BYTES.bytesize, PNG_BYTES ], [ result.file.content_type, result.file.bytes, result.file.io.read ]
    assert_not_requested :get, "https://files.acme-cdn.com/a.png?sig=1", headers: { "Authorization" => /.+/ }
  end

  test "finish when the file cannot be fetched is a known failure naming the reason" do
    async_operation(FILE_ASYNC)
    stub_status(status: "succeeded", output: { url: "https://files.acme-cdn.com/a.png?sig=1" })
    stub_request(:get, "https://files.acme-cdn.com/a.png?sig=1").to_return(status: 302, headers: { "Location" => "https://x.example/b" })

    result = @transport.finish(port_handle("job-1"))

    assert_not_predicate result, :ok?
    assert_not_predicate result, :unknown?
    assert_match(/\APayments finished, but its file could not be fetched: .*redirect/, result.error)
    assert_not_includes result.error, "sig=1"
  end

  test "finish when the host sends a malformed response is a known failure" do
    async_operation(FILE_ASYNC)
    stub_status(status: "succeeded", output: { url: "https://files.acme-cdn.com/a.png" })
    stub_request(:get, "https://files.acme-cdn.com/a.png").to_raise(Net::HTTPBadResponse)

    result = @transport.finish(port_handle("job-1"))

    assert_not_predicate result, :ok?
    assert_not_predicate result, :unknown?
    assert_match(/file could not be fetched/, result.error)
  end

  test "finish without a result URL is a known failure" do
    async_operation(FILE_ASYNC)
    stub_status(status: "succeeded", output: {})

    result = @transport.finish(port_handle("job-1"))

    assert_not_predicate result, :ok?
    assert_not_predicate result, :unknown?
    assert_match(/file could not be fetched/, result.error)
  end

  test "finish when the status is still running is a known failure, not unknown" do
    stub_status(status: "running")

    result = @transport.finish(port_handle("job-1"))

    assert_not_predicate result, :ok?
    assert_not_predicate result, :unknown?
    assert_equal "Payments is no longer finished", result.error
  end

  test "finish when the status cannot be read says so instead of claiming the job is no longer finished" do
    stub_request(:get, "https://api.example.com/v1/jobs/job-1").to_return(status: 503)

    result = @transport.finish(port_handle("job-1"))

    assert_not_predicate result, :ok?
    assert_not_predicate result, :unknown?
    assert_match(/\APayments could not be asked for its result/, result.error)
  end

  test "the poll hint is the operation's positive hint, and nothing without one" do
    assert_nil @transport.poll_hint_seconds(async_operation)
    assert_nil @transport.poll_hint_seconds(@refund)
    async_operation.update!(async_config: ASYNC.merge("poll_hint_seconds" => 45))

    assert_equal 45, @transport.poll_hint_seconds(async_operation)
  end

  test "a done status whose result is a URL says a file is to be fetched" do
    async_operation(FILE_ASYNC)
    stub_status(status: "succeeded", output: { url: "https://files.acme-cdn.com/a.png" })

    status = @transport.status(port_handle("job-1"))

    assert_equal [ "done", true ], [ status.state, status.file ]
  end
end
