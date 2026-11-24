# frozen_string_literal: true

require "test_helper"

module Actions
  class PipelineAsyncRestTest < ActiveJob::TestCase
    ASYNC = {
      "handle" => { "body_path" => "id" },
      "status" => { "path" => "/jobs/{handle}", "state_path" => "status", "done_values" => [ "succeeded" ],
                    "failed_values" => [ "failed" ], "error_path" => "error.message" },
      "result" => { "result_url_path" => "output.url", "content_types" => [ "image/png" ] },
      "result_hosts" => [ "files.acme-cdn.com" ],
      "deadline_seconds" => 900
    }.freeze
    PNG_BYTES = Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==").freeze
    SECRET = "tok-SECRET-123456789"
    STATUS_URL = "https://api.example.com/v1/jobs/job-1"

    setup do
      resolve_hosts_publicly!
      @company = create(:company)
      @user = create(:user, company: @company)
      @project = create(:project, company: @company, owner: @user)
      @workflow = create(:workflow, scope: @project)
      @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
      create(:config_item, scope: @project, name: "API_KEY", item_type: :secret, value: SECRET)
      connector = create(:api_connector, scope: @project, name: "Imagen", base_url: "https://api.example.com/v1",
                                         auth_type: "bearer", auth_config: { "config_item_name" => "API_KEY" })
      @operation = create(:api_operation, api_connector: connector, name: "generate", http_method: "POST", path: "/images",
                                          effect: "write", async_config: ASYNC, cost_cents: 50)
      @step_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow))
      stub_request(:post, "https://api.example.com/v1/images")
        .to_return(status: 202, body: { id: "job-1" }.to_json, headers: { "Content-Type" => "application/json" })
    end

    def config(output_name: nil, operation: @operation, arguments: {})
      { "target" => "rest_operation", "api_operation_id" => operation.id, "arguments" => arguments, "effect" => "write",
        "output_name" => output_name }.compact
    end

    def start_async(step_run = @step_run, arguments: {})
      Pipeline.start(step_run: step_run, kind_config: config(output_name: "image.png", arguments: arguments), depends_on_step_ids: [])
    end

    def status_returns(state, url: nil, error: nil, code: 200)
      body = { status: state, output: ({ url: url } if url), error: ({ message: error } if error) }.compact
      stub_request(:get, STATUS_URL).to_return(status: code, body: body.to_json, headers: { "Content-Type" => "application/json" })
    end

    def poll(handle) = Pipeline.status(handle: { "tool_result_id" => handle })["state"]

    def finish(handle, stopped: nil, step_run: @step_run)
      Pipeline.finish(step_run: step_run, handle: { "tool_result_id" => handle }, stopped: stopped,
                      kind_config: config(output_name: "image.png"))
    end

    test "an async REST action submits once, waits, downloads its file and completes with it as output" do
      started = start_async
      assert_equal "async", started["mode"]
      assert_match(/\Aaction_job:\d+\z/, started["tool_result_id"])
      assert_equal ActionJob.sole.workflow_deadline_seconds, started["deadline_seconds"]
      handle = started["tool_result_id"]

      status_returns("running")
      assert_equal "processing", poll(handle)
      status_returns("succeeded", url: "https://files.acme-cdn.com/out.png")
      stub_request(:get, "https://files.acme-cdn.com/out.png")
        .to_return(body: PNG_BYTES, headers: { "Content-Type" => "image/png" })
      assert_enqueued_with(job: Actions::FetchResultJob) { assert_equal "processing", poll(handle) }
      assert_equal "processing", poll(handle)
      perform_enqueued_jobs
      assert_equal "completed", poll(handle)

      assert_equal({ "outcome" => "completed" }, finish(handle))
      assert_equal [ "image.png" ], @run.workflow_run_assets.pluck(:name)
      assert_equal PNG_BYTES, @run.workflow_run_assets.sole.file.read
      assert_equal [ "succeeded", 1 ], [ ActionCall.sole.outcome, ActionJob.sole.polls ]
      assert_match(/\ACalled Imagen · POST \/images \(write\) in [\d.]+ s\z/, @step_run.reload.step_note)
      assert_equal "completed", @step_run.state
      assert_requested :post, "https://api.example.com/v1/images", times: 1
    end

    test "an inline result completes without a download job" do
      @operation.update!(async_config: ASYNC.merge("result" => { "result_path" => "output" }))
      handle = start_async["tool_result_id"]
      stub_request(:get, STATUS_URL).to_return(status: 200, headers: { "Content-Type" => "application/json" },
                                               body: { status: "succeeded", output: { "text" => "hi" } }.to_json)

      assert_no_enqueued_jobs { assert_equal "completed", poll(handle) }
      assert_equal({ "outcome" => "completed" }, finish(handle))
      assert_equal({ "text" => "hi" }, JSON.parse(@run.workflow_run_assets.sole.file.read))
    end

    test "a second start after the submit was sent is outcome unknown and the job closes unknown" do
      start_async
      again = Pipeline.start(step_run: @step_run.reload, kind_config: config, depends_on_step_ids: [])

      assert_equal [ "done", "failed", "action_outcome_unknown" ], [ again["mode"], @step_run.reload.state, @step_run.error_category ]
      job = ActionJob.sole
      assert_equal [ "failed", true ], [ job.state, job.outcome_unknown ]
      assert_equal "unknown", ActionCall.sole.outcome
      assert_requested :post, "https://api.example.com/v1/images", times: 1
    end

    test "a submit that may have been received is unknown and closes the job" do
      stub_request(:post, "https://api.example.com/v1/images").to_raise(Net::ReadTimeout)

      result = start_async

      assert_equal [ "done", "failed", "action_outcome_unknown" ], [ result["mode"], @step_run.reload.state, @step_run.error_category ]
      assert_equal [ "failed", true ], ActionJob.sole.slice(:state, :outcome_unknown).values
      assert_equal "unknown", ActionCall.sole.outcome
    end

    test "a submit the provider refused fails the step and the job without unknown" do
      stub_request(:post, "https://api.example.com/v1/images").to_return(status: 422, body: "no")

      start_async

      assert_equal [ "failed", "action_failed" ], [ @step_run.reload.state, @step_run.error_category ]
      assert_equal [ "failed", false ], ActionJob.sole.slice(:state, :outcome_unknown).values
      assert_equal "failed", ActionCall.sole.outcome
    end

    test "an operation whose async section lost its deadline is refused before anything is sent" do
      @operation.update_column(:async_config, ASYNC.except("deadline_seconds"))

      start_async

      assert_equal [ "failed", "action_failed" ], [ @step_run.reload.state, @step_run.error_category ]
      assert_match(/incomplete asynchronous settings/, @step_run.error_message)
      assert_not_requested :post, "https://api.example.com/v1/images"
      assert_equal [ 0, 0 ], [ ActionJob.count, ActionCall.count ]
    end

    test "the provider's failure fails the step with its redacted error" do
      handle = start_async["tool_result_id"]
      status_returns("failed", error: "bad prompt #{SECRET}")

      assert_equal "failed", poll(handle)
      result = finish(handle)

      assert_equal({ "outcome" => "failed" }, result)
      assert_equal [ "failed", "action_failed" ], [ @step_run.reload.state, @step_run.error_category ]
      assert_includes @step_run.error_message, "bad prompt [redacted]"
      assert_not_includes @step_run.error_message, SECRET
      assert_equal "failed", ActionCall.sole.outcome
    end

    test "past its deadline the step fails cleanly as timed out, not unknown" do
      handle = start_async["tool_result_id"]
      travel 16.minutes
      status_returns("running")

      assert_equal "timed_out", poll(handle)
      result = finish(handle)

      assert_equal [ "failed", "failed", "action_timed_out" ], [ result["outcome"], @step_run.reload.state, @step_run.error_category ]
      assert_match(/did not finish within 15 minutes\. It may still finish and charge for it/, @step_run.error_message)
      assert_equal "failed", ActionCall.sole.outcome
      assert_equal "timed_out", ActionJob.sole.state
    end

    test "a job still open when the workflow gives up is timed out at finish" do
      handle = start_async["tool_result_id"]

      result = finish(handle)

      assert_equal [ "failed", "action_timed_out" ], [ result["outcome"], @step_run.reload.error_category ]
      assert_equal "timed_out", ActionJob.sole.state
    end

    test "five transient status errors in a row fail the job; one success in between resets the count" do
      handle = start_async["tool_result_id"]
      stub_request(:get, STATUS_URL).to_return(status: 503)
      4.times { assert_equal "processing", poll(handle) }
      assert_equal 4, ActionJob.sole.consecutive_poll_errors
      status_returns("running")
      assert_equal "processing", poll(handle)
      assert_equal 0, ActionJob.sole.consecutive_poll_errors
      stub_request(:get, STATUS_URL).to_return(status: 503)
      4.times { assert_equal "processing", poll(handle) }

      assert_equal "failed", poll(handle)
      assert_match(/status could not be read 5 times in a row/, ActionJob.sole.error)
      assert_equal({ "outcome" => "failed" }, finish(handle))
      assert_equal "action_failed", @step_run.reload.error_category
    end

    test "a cancelled step closes its submitted job as unknown and its call as unknown" do
      handle = start_async["tool_result_id"]

      result = finish(handle, stopped: "cancelled")

      assert_equal({ "outcome" => "cancelled" }, result)
      job = ActionJob.sole
      assert_equal [ "failed", true ], [ job.state, job.outcome_unknown ]
      assert_equal "unknown", ActionCall.sole.outcome
      assert_match(/cancelled while Imagen/, ActionCall.sole.error)
    end

    test "a skipped step whose job already completed records its call as succeeded" do
      handle = start_async["tool_result_id"]
      ActionJob.sole.update!(state: "completed")

      assert_equal({ "outcome" => "skipped" }, finish(handle, stopped: "skipped"))
      assert_equal "succeeded", ActionCall.sole.outcome
    end

    test "a capped run refuses the async submit before anything is sent" do
      @run.update_columns(budget_cents: 10)

      result = start_async

      assert_equal [ "done", "failed", "budget_exceeded" ], [ result["mode"], @step_run.reload.state, @step_run.error_category ]
      assert_not_requested :post, "https://api.example.com/v1/images"
      assert_equal [ 0, 0 ], [ ActionJob.count, ActionCall.count ]
    end

    test "a synchronous REST operation still runs in the start" do
      sync = create(:api_operation, api_connector: @operation.api_connector, name: "ping", http_method: "GET", path: "/ping")
      stub_request(:get, "https://api.example.com/v1/ping").to_return(status: 200, body: "{}", headers: { "Content-Type" => "application/json" })
      kind_config = config(operation: sync).merge("effect" => "read")

      result = Pipeline.start(step_run: @step_run, kind_config: kind_config, depends_on_step_ids: [])

      assert_equal({ "mode" => "done", "outcome" => "completed" }, result)
      assert_equal 0, ActionJob.count
    end

    test "a Wrapper action still runs through ToolResult" do
      tool = create(:tool, scope: @project)
      wrapper = { "target" => "wrapper", "tool_id" => tool.id, "arguments" => {}, "effect" => "write" }
      mock_temporal_start

      started = Pipeline.start(step_run: @step_run, kind_config: wrapper, depends_on_step_ids: [])

      assert_kind_of Integer, started["tool_result_id"]
      assert_equal({ "state" => "processing" }, Pipeline.status(handle: { "tool_result_id" => started["tool_result_id"] }))
      assert_equal 0, ActionJob.count
    end

    test "a job whose file was never fetched is closed at finish as a call that succeeded, with fetch wording" do
      handle = start_async["tool_result_id"]
      ActionJob.sole.update!(provider_done_at: Time.current, fetch_enqueued_at: Time.current)

      result = finish(handle)

      assert_equal [ "failed", "action_timed_out" ], [ result["outcome"], @step_run.reload.error_category ]
      assert_match(/finished, but its result could not be fetched in time/, @step_run.error_message)
      assert_no_match(/may still finish and charge/, @step_run.error_message)
      assert_equal "succeeded", ActionCall.sole.outcome
    end

    test "a job that is gone answers failed to a poll and fails the step at finish instead of raising" do
      handle = start_async["tool_result_id"]
      missing = "action_job:#{ActionJob.sole.id + 1000}"

      assert_equal "failed", poll(missing)
      assert_equal({ "outcome" => "failed" }, finish(missing))
      assert_equal "failed", @step_run.reload.state
      assert handle
    end

    test "a secret the provider echoes in an inline result never reaches the step output" do
      @operation.update!(async_config: ASYNC.merge("result" => { "result_path" => "output" }))
      handle = start_async["tool_result_id"]
      stub_request(:get, STATUS_URL).to_return(status: 200, headers: { "Content-Type" => "application/json" },
                                               body: { status: "succeeded", output: { "text" => "key #{SECRET}" } }.to_json)

      assert_equal "completed", poll(handle)
      finish(handle)

      content = @run.workflow_run_assets.sole.file.read
      assert_not_includes content, SECRET
    end

    test "a 60-second video at 10 cents a second is refused under a 5-dollar cap before anything is sent" do
      @operation.update!(unit_cost_cents: 10, quantity_path: "body.duration_seconds")
      @run.update_columns(budget_cents: 500)

      result = start_async(arguments: { "body" => { "duration_seconds" => 60 } })

      assert_equal [ "done", "failed", "budget_exceeded" ], [ result["mode"], @step_run.reload.state, @step_run.error_category ]
      assert_not_requested :post, "https://api.example.com/v1/images"
      assert_equal [ 0, 0 ], [ ActionJob.count, ActionCall.count ]
    end

    test "a 20-second video fits the same cap and its estimate is recorded on the call" do
      @operation.update!(unit_cost_cents: 10, quantity_path: "body.duration_seconds")
      @run.update_columns(budget_cents: 500)

      start_async(arguments: { "body" => { "duration_seconds" => 20 } })

      assert_equal 200, ActionCall.sole.estimated_cost_cents
      assert_equal 200, Budgets::Ledger.run_spent_cents(@run.id)
    end

    test "an omitted quantity on a unit-priced operation with no flat cost is estimated at one unit and refused under a smaller cap" do
      @operation.update!(cost_cents: nil, unit_cost_cents: 10, quantity_path: "body.duration_seconds")
      @run.update_columns(budget_cents: 5)

      %w[omitted 1e3 8\ ].each do |quantity|
        arguments = quantity == "omitted" ? {} : { "body" => { "duration_seconds" => quantity } }
        step_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow))
        start_async(step_run, arguments: arguments)

        assert_equal [ "failed", "budget_exceeded" ], [ step_run.reload.state, step_run.error_category ], quantity
      end
      assert_not_requested :post, "https://api.example.com/v1/images"
    end

    test "arguments that cannot be resolved are refused before the budget is read" do
      @run.update_columns(budget_cents: 10)

      result = Pipeline.start(step_run: @step_run, kind_config: config(arguments: { "body" => "{{context:missing}}" }),
                              depends_on_step_ids: [])

      assert_equal [ "done", "failed", "action_invalid_arguments" ], [ result["mode"], @step_run.reload.state, @step_run.error_category ]
      assert_equal [ 0, 0 ], [ ActionJob.count, ActionCall.count ]
    end

    test "the provider's reported cost is recorded on the call and does not settle the ledger" do
      @operation.update!(unit_cost_cents: 10, quantity_path: "body.duration_seconds",
                         async_config: ASYNC.merge("result" => { "result_path" => "output", "cost_path" => "metrics.cost_usd",
                                                                 "cost_multiplier" => 100 }))
      handle = start_async(arguments: { "body" => { "duration_seconds" => 8 } })["tool_result_id"]
      stub_request(:get, STATUS_URL).to_return(status: 200, headers: { "Content-Type" => "application/json" },
                                               body: { status: "succeeded", output: "ok", metrics: { cost_usd: 0.42 } }.to_json)

      assert_equal "completed", poll(handle)
      finish(handle)

      call = ActionCall.sole
      assert_equal [ 80, 42 ], [ call.estimated_cost_cents, call.reported_cost_cents ]
      assert_equal 80, Budgets::Ledger.run_spent_cents(@run.id)
    end
  end
end
