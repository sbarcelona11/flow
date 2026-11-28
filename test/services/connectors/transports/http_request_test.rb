# frozen_string_literal: true

require "test_helper"

class Connectors::Transports::HttpRequestTest < ActiveSupport::TestCase
  SECRET = "sk-live-1234567890"
  Reply = Egress::UrlReader::Reply

  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @item = create(:config_item, scope: @project, name: "API_KEY", item_type: :secret, value: SECRET)
    @project.update!(settings: { "http_allowed_hosts" => [ "api.example.com" ] })
    @transport = Connectors::Registry.fetch(:http_request).new
    @seen = []
  end

  def ok_reply(body: '{"a":1}', content_type: "application/json") =
    Reply.new(ok: true, status: 200, content_type: content_type, body: body, error: nil)

  def failed(error) = Reply.new(ok: false, status: nil, content_type: nil, body: nil, error: error)

  def stub_reader(reply)
    seen = @seen
    Egress::UrlReader.stubs(:call).with { |**kw| seen << kw }.returns(reply)
  end

  def config(**extra)
    { "target" => "http_request", "effect" => "read", "method" => "GET", "timeout_seconds" => 30, "max_bytes" => 1_048_576,
      "output_name" => "response.json", "arguments" => { "url" => "https://api.example.com/v1/items" } }.merge(extra.stringify_keys)
  end

  def run_call(kind_config, arguments = nil)
    arguments ||= kind_config["arguments"]
    context = Connectors::Context.new(project: @project, user: @user, step_run_id: 1, run_id: 2, kind_config: kind_config)
    operation = @transport.find_operation(@project, kind_config)
    @transport.call(connection: @project, operation: operation, arguments: arguments, context: context)
  end

  test "it is registered for the http_request target and is always a read" do
    assert_equal Connectors::Transports::HttpRequest, Connectors::Registry.for_target("http_request")
    operation = @transport.operations(@project).sole
    assert_equal [ "Read a URL", "read" ], [ operation.name, operation.base_effect ]
    assert_equal "Read a URL · api.example.com", @transport.label(@project, @transport.find_operation(@project, config))
    assert_equal "api.example.com", @transport.recorded_name(config, operation)
  end

  test "a JSON answer is structured and the query is appended" do
    stub_reader(ok_reply)

    result = run_call(config, { "url" => "https://api.example.com/v1/items?x=1", "query" => { "lang" => "en", "q" => "a b" } })

    assert_predicate result, :ok?
    assert_equal({ "a" => 1 }, result.structured)
    assert_not_predicate result, :unknown?
    request = @seen.sole
    assert_equal "https://api.example.com/v1/items?x=1&lang=en&q=a+b", request[:url]
    assert_equal [ 30, 1_048_576 ], request.values_at(:timeout_seconds, :max_bytes)
  end

  test "a query is appended before a fragment, not into it" do
    stub_reader(ok_reply)
    run_call(config, { "url" => "https://api.example.com/v1#frag", "query" => { "a" => "1" } })

    assert_equal "https://api.example.com/v1?a=1#frag", @seen.sole[:url]
  end

  test "a text answer is text" do
    stub_reader(ok_reply(body: "hello", content_type: "text/plain"))

    result = run_call(config("output_name" => "page.txt"))

    assert_equal [ true, "hello", nil ], [ result.ok?, result.text, result.structured ]
  end

  test "a secret is sent only to an allowed host" do
    stub_reader(ok_reply)

    run_call(config(secret_id: @item.id, secret_header: "Authorization", secret_prefix: "Bearer "))
    assert_equal "Bearer #{SECRET}", @seen.sole[:headers]["Authorization"]

    @seen.clear
    @project.update!(settings: { "http_allowed_hosts" => [] })
    result = run_call(config(secret_id: @item.id, secret_header: "Authorization", secret_prefix: "Bearer "))

    assert_equal "api.example.com is not on this project's allowed hosts, so a secret can't be sent to it. Add it in Project settings.", result.error
    assert_empty @seen
  end

  test "a custom secret header replaces a header of the same name, whatever its case" do
    stub_reader(ok_reply)

    run_call(config(secret_id: @item.id, secret_header: "X-Api-Key", "arguments" => { "url" => "https://api.example.com/", "headers" => { "x-api-key" => "mine", "Accept" => "a" } }))

    assert_equal({ "Accept" => "a", "X-Api-Key" => SECRET }, @seen.sole[:headers])
  end

  test "a substituted path cannot change the host" do
    stub_reader(ok_reply)
    declared = config(secret_id: @item.id, "arguments" => { "url" => "https://api.example.com{{context:input.x}}" })

    result = run_call(declared, { "url" => "https://api.example.com@evil.example/" })

    assert_equal "The resolved URL points to evil.example instead of api.example.com.", result.error
    assert_empty @seen
  end

  test "a substituted host suffix or port prefix cannot change the host either" do
    stub_reader(ok_reply)
    declared = config("arguments" => { "url" => "https://api.example.com{{context:input.x}}" })

    assert_equal "The resolved URL points to api.example.com.evil.example instead of api.example.com.",
                 run_call(declared, { "url" => "https://api.example.com.evil.example/" }).error
    assert_empty @seen
  end

  test "a URL with no literal host is refused" do
    result = run_call(config("arguments" => { "url" => "{{context:input.u}}" }), { "url" => "https://api.example.com/" })

    assert_equal "url must start with https:// and a host name, before any {{…}} value", result.error
  end

  test "a resolved argument that is not text is refused" do
    assert_not_predicate run_call(config, { "url" => 5 }), :ok?
  end

  test "headers that smuggle a credential after substitution are refused" do
    stub_reader(ok_reply)
    result = run_call(config, { "url" => "https://api.example.com/", "headers" => { "Cookie" => "a=b" } })

    assert_equal "header Cookie can't be set here; use the secret setting for credentials", result.error
    assert_empty @seen
  end

  test "hostile header names from a substituted whole object are refused before the reader is called" do
    stub_reader(ok_reply)
    declared = config(secret_id: @item.id, "arguments" => { "url" => "https://api.example.com/v1", "headers" => "{{context:input.h}}" })
    [ "X: 1\r\nHost: api.example.com\r\n\r\nDELETE /v1/items/42 HTTP/1.1\r\nX-Pad", "Cookie ", " Authorization", "X-HTTP-Method-Override", "A:B", "Bad Name" ].each do |name|
      result = run_call(declared, { "url" => "https://api.example.com/v1", "headers" => { name => "a" } })

      assert_not_predicate result, :ok?, name.inspect
      assert_not_predicate result, :unknown?
      assert_no_match(/[\r\n]/, result.error)
    end
    assert_empty @seen
  end

  test "a failure inside the transport is a known failure and never carries the secret" do
    Egress::UrlReader.stubs(:call).raises(RuntimeError, "boom #{SECRET}")

    result = run_call(config(secret_id: @item.id))

    assert_equal [ false, false ], [ result.ok?, result.unknown? ]
    assert_equal "Read a URL failed (RuntimeError).", result.error
  end

  test "a failure before the request is built is a known failure too" do
    context = Connectors::Context.new(project: @project, user: @user, step_run_id: 1, run_id: 2, kind_config: nil)

    result = @transport.call(connection: @project, operation: @transport.operations(@project).first, arguments: nil, context: context)

    assert_equal [ false, false ], [ result.ok?, result.unknown? ]
  end

  test "the secret header is refused at run time if it is a framing or override header" do
    stub_reader(ok_reply)

    result = run_call(config(secret_id: @item.id, secret_header: "X-HTTP-Method-Override"))

    assert_equal "secret_header must be a header name", result.error
    assert_empty @seen
  end

  test "the .json check ignores case" do
    stub_reader(ok_reply(body: "<html>", content_type: "text/html"))

    assert_equal "The answer is not JSON, but the output is a .json file; name the output .txt or .md.", run_call(config("output_name" => "A.JSON")).error
  end

  test "a secret that is not a secret item of this project is refused" do
    stub_reader(ok_reply)
    other = create(:config_item, scope: create(:project, :standalone), name: "API_KEY", item_type: :secret, value: "sk-other-1234567890")

    assert_equal "The secret must be a secret Config Item of this project.", run_call(config(secret_id: other.id)).error
    assert_empty @seen
  end

  test "the reader's refusal is carried, redacted" do
    stub_reader(failed("api.example.com answered 401: bad #{SECRET}"))

    result = run_call(config(secret_id: @item.id))

    assert_equal "api.example.com answered 401: bad [redacted]", result.error
    assert_not_predicate result, :unknown?
  end

  test "the reader is handed a redactor that knows the secret and its header value" do
    stub_reader(ok_reply)
    run_call(config(secret_id: @item.id, secret_prefix: "Bearer "))

    redact = @seen.sole[:redactor]
    assert_equal "a [redacted] b [redacted]", redact.call("a #{SECRET} b Bearer #{SECRET}")
  end

  test "the secret echoed in the answer is redacted in the result" do
    stub_reader(ok_reply(body: "token #{SECRET}", content_type: "text/plain"))
    assert_equal "token [redacted]", run_call(config(secret_id: @item.id, "output_name" => "page.txt")).text

    stub_reader(ok_reply(body: { SECRET => 1, "n" => [ SECRET ] }.to_json))
    result = run_call(config(secret_id: @item.id))
    assert_equal({ "[redacted]" => 1, "n" => [ "[redacted]" ] }, result.structured)
  end

  test "the secret echoed in the body is redacted in the stored output" do
    stub_reader(ok_reply(body: "token #{SECRET}", content_type: "text/plain"))
    workflow = create(:workflow, scope: @project)
    run = create(:workflow_run, :running, project: @project, workflow: workflow, user: @user)
    step_run = create(:step_run, workflow_run: run, step: create(:step, workflow: workflow))

    Actions::Pipeline.start(step_run: step_run, kind_config: config(secret_id: @item.id, "output_name" => "page.txt"), depends_on_step_ids: [])

    assert_equal "completed", step_run.reload.state
    assert_equal "token [redacted]", run.workflow_run_assets.find_by!(name: "page.txt").file.read
    call = ActionCall.last
    assert_equal [ "http_request", "api.example.com", "read", "succeeded" ], [ call.target_type, call.tool_name, call.effect, call.outcome ]
  end

  test "a refused request through the pipeline fails the step without leaking the secret" do
    stub_reader(failed("api.example.com answered 403: #{SECRET}"))
    workflow = create(:workflow, scope: @project)
    run = create(:workflow_run, :running, project: @project, workflow: workflow, user: @user)
    step_run = create(:step_run, workflow_run: run, step: create(:step, workflow: workflow))

    Actions::Pipeline.start(step_run: step_run, kind_config: config(secret_id: @item.id), depends_on_step_ids: [])

    step_run.reload
    assert_equal [ "failed", "action_failed" ], [ step_run.state, step_run.error_category ]
    assert_not_includes step_run.error_message, SECRET
    assert_not_includes ActionCall.last.error.to_s, SECRET
  end

  test "a non-JSON answer into a .json output is refused" do
    stub_reader(ok_reply(body: "<html>", content_type: "text/html"))

    assert_equal "The answer is not JSON, but the output is a .json file; name the output .txt or .md.", run_call(config).error

    stub_reader(ok_reply(body: "<html>", content_type: "application/json"))
    assert_equal "The answer is not JSON, but the output is a .json file; name the output .txt or .md.", run_call(config).error
  end

  test "a JSON body under a text type is accepted into a .json output as text" do
    stub_reader(ok_reply(body: "[1,2]", content_type: "text/plain"))

    result = run_call(config)

    assert_equal [ true, "[1,2]" ], [ result.ok?, result.text ]
  end

  test "an answer that is not text is refused" do
    stub_reader(ok_reply(body: "\xFF\xD8\xFF".b, content_type: "image/jpeg"))
    assert_equal "The answer from api.example.com is not text.", run_call(config("output_name" => "a.txt")).error

    stub_reader(ok_reply(body: "a\0b", content_type: "text/plain"))
    assert_equal "The answer from api.example.com is not text.", run_call(config("output_name" => "a.txt")).error
  end
end
