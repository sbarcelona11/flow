# frozen_string_literal: true

require "test_helper"

module Actions
  class PipelineRateLimitTest < ActiveJob::TestCase
    ASYNC = {
      "handle" => { "body_path" => "id" },
      "status" => { "path" => "/jobs/{handle}", "state_path" => "status", "done_values" => [ "succeeded" ],
                    "failed_values" => [ "failed" ] },
      "result" => { "result_path" => "output" },
      "deadline_seconds" => 900
    }.freeze
    STATUS_URL = "https://api.example.com/v1/jobs/job-1"
    JSON_TYPE = { "Content-Type" => "application/json" }.freeze

    setup do
      resolve_hosts_publicly!
      @project = create(:project, :standalone)
      @workflow = create(:workflow, scope: @project)
      @run = create(:workflow_run, :running, project: @project, workflow: @workflow)
      @connector = create(:api_connector, scope: @project, base_url: "https://api.example.com/v1",
                                          rate_limit: { "requests" => 1, "per_seconds" => 60 })
      @operation = create(:api_operation, api_connector: @connector, name: "generate", http_method: "POST", path: "/images",
                                          effect: "write", async_config: ASYNC)
      @sync = create(:api_operation, api_connector: @connector, name: "ping", http_method: "GET", path: "/ping")
      @first = step_run
      @second = step_run
      stub_request(:post, "https://api.example.com/v1/images").to_return(status: 202, body: { id: "job-1" }.to_json, headers: JSON_TYPE)
      stub_request(:get, "https://api.example.com/v1/ping").to_return(status: 200, body: "{}", headers: JSON_TYPE)
      stub_request(:get, STATUS_URL).to_return(status: 200, body: { status: "running" }.to_json, headers: JSON_TYPE)
    end

    def step_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow))

    def config(operation = @operation)
      { "target" => "rest_operation", "api_operation_id" => operation.id, "arguments" => {},
        "effect" => operation == @sync ? "read" : "write" }
    end

    def start(step_run, operation = @operation, depends_on: [])
      Pipeline.start(step_run: step_run, kind_config: config(operation), depends_on_step_ids: depends_on)
    end

    def status(started) = Pipeline.status(handle: { "tool_result_id" => started["tool_result_id"] })

    def job_of(step_run) = ActionJob.find_by!(step_run: step_run)

    test "a burst waits instead of failing, and each step is sent exactly once" do
      assert_equal "async", start(@first)["mode"]
      queued = start(@second)

      assert_equal [ "queued", nil ], [ job_of(@second).state, @second.reload.action_attempted_at ]
      assert_equal 0, ActionCall.where(step_run: @second).count
      assert_equal "processing", status(queued)["state"]
      assert_equal "queued", job_of(@second).state
      travel 61.seconds
      assert_equal "processing", status(queued)["state"]

      job = job_of(@second)
      assert_equal [ "processing", "job-1" ], [ job.state, job.handle ]
      assert_not_nil job.submitted_at
      assert_equal 1, ActionCall.where(step_run: @second).count
      assert_requested :post, "https://api.example.com/v1/images", times: 2
    end

    test "a retried start of a queued step returns the same handle and sends nothing" do
      start(@first)
      handles = 2.times.map { start(@second)["tool_result_id"] }

      assert_equal 1, handles.uniq.size
      assert_equal 1, ActionJob.where(step_run: @second).count
      assert_requested :post, "https://api.example.com/v1/images", times: 1
    end

    test "a queued job that is cancelled is never sent" do
      start(@first)
      queued = start(@second)

      finish = Pipeline.finish(step_run: @second, handle: { "tool_result_id" => queued["tool_result_id"] }, stopped: "cancelled",
                               kind_config: config)

      assert_equal "cancelled", finish["outcome"]
      job = job_of(@second)
      assert_equal [ "failed", false, "cancelled before it was sent" ], [ job.state, job.outcome_unknown, job.error ]
      assert_equal 0, ActionCall.where(step_run: @second).count
      assert_equal 1, RateLimitWindow.sum(:count)
      travel 61.seconds
      assert_equal "failed", status(queued)["state"]
      assert_requested :post, "https://api.example.com/v1/images", times: 1
      assert_equal 1, RateLimitWindow.sum(:count)
    end

    test "a step that ended while its job queued is never sent by a later poll" do
      start(@first)
      queued = start(@second)
      @second.update_columns(state: "skipped")
      travel 61.seconds

      assert_equal "failed", status(queued)["state"]
      assert_equal [ false, "cancelled before it was sent" ], job_of(@second).slice(:outcome_unknown, :error).values
      assert_equal [ 0, 1 ], [ ActionCall.where(step_run: @second).count, RateLimitWindow.sum(:count) ]
    end

    test "a queued job whose run reached its cap meanwhile fails at submit with nothing sent" do
      start(@first)
      queued = start(@second)
      @operation.update!(cost_cents: 50)
      @run.update_columns(budget_cents: 10)
      travel 61.seconds

      assert_equal "failed", status(queued)["state"]
      assert_equal [ "failed", "budget_exceeded" ], [ @second.reload.state, @second.error_category ]
      assert_equal [ false, 0 ], [ job_of(@second).outcome_unknown, ActionCall.where(step_run: @second).count ]
      assert_requested :post, "https://api.example.com/v1/images", times: 1
    end

    test "a queued job past its deadline times out with the rate-limit reason" do
      start(@first)
      queued = start(@second)
      travel 901.seconds

      assert_equal "timed_out", status(queued)["state"]
      assert_match(/free slot at .+ until its deadline/, job_of(@second).error)
      assert_equal 0, ActionCall.where(step_run: @second).count
      assert_requested :post, "https://api.example.com/v1/images", times: 1
    end

    test "a sync operation on a limited connector queues and completes at the poll that sends it" do
      assert_equal "completed", start(@first, @sync)["outcome"]
      queued = start(@second, @sync)

      assert_equal "async", queued["mode"]
      assert_equal "processing", status(queued)["state"]
      assert_requested :get, "https://api.example.com/v1/ping", times: 1
      travel 61.seconds
      assert_equal "completed", status(queued)["state"]

      assert_equal [ "completed", "completed" ], [ @second.reload.state, job_of(@second).state ]
      assert_equal "succeeded", ActionCall.find_by!(step_run: @second).outcome
      assert_requested :get, "https://api.example.com/v1/ping", times: 2
      assert_equal({ "outcome" => "completed" },
                   Pipeline.finish(step_run: @second, handle: { "tool_result_id" => queued["tool_result_id"] }, stopped: nil,
                                   kind_config: config(@sync)))
    end

    test "a queued sync call that fails closes its job and step, not as unknown" do
      start(@first, @sync)
      queued = start(@second, @sync)
      stub_request(:get, "https://api.example.com/v1/ping").to_return(status: 422, body: "no")
      travel 61.seconds

      assert_equal "failed", status(queued)["state"]
      assert_equal [ "failed", false ], [ @second.reload.state, job_of(@second).outcome_unknown ]
    end

    test "status polls are never counted against the limit" do
      started = start(@first)
      3.times { status(started) }

      assert_equal 1, RateLimitWindow.sum(:count)
    end

    test "concurrency holds a call back while enough jobs are in flight" do
      @connector.update!(rate_limit: { "requests" => 100, "per_seconds" => 60, "concurrency" => 1 })
      start(@first)
      queued = start(@second)

      assert_equal "processing", status(queued)["state"]
      assert_equal "queued", job_of(@second).state
      job_of(@first).complete!
      assert_equal "processing", status(queued)["state"]
      assert_equal "processing", job_of(@second).state
    end

    test "a job that left the queue without a recorded submit is unknown and never sent again" do
      start(@first)
      queued = start(@second)
      job_of(@second).update_columns(state: "processing")
      travel 61.seconds

      assert_equal "failed", status(queued)["state"]
      assert job_of(@second).outcome_unknown
      assert_requested :post, "https://api.example.com/v1/images", times: 1
    end

    test "a queued submit whose outcome is unknown fails the job as unknown and is never sent again" do
      start(@first)
      queued = start(@second)
      stub_request(:post, "https://api.example.com/v1/images").to_raise(Net::ReadTimeout)
      travel 61.seconds

      assert_equal "failed", status(queued)["state"]
      assert_equal "failed", status(queued)["state"]
      assert_equal [ "failed", true ], job_of(@second).slice(:state, :outcome_unknown).values
      assert_equal "unknown", ActionCall.find_by!(step_run: @second).outcome
      assert_requested :post, "https://api.example.com/v1/images", times: 2
    end

    test "a connector without a limit is untouched" do
      @connector.update!(rate_limit: nil)

      assert_equal %w[async async], [ start(@first)["mode"], start(@second)["mode"] ]
      assert_equal 0, RateLimitWindow.count
      assert_requested :post, "https://api.example.com/v1/images", times: 2
    end
  end
end
