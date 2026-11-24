# frozen_string_literal: true

require "test_helper"

module Actions
  class JobPollTest < ActiveJob::TestCase
    ASYNC = {
      "handle" => { "body_path" => "id" },
      "status" => { "path" => "/jobs/{handle}", "state_path" => "status", "done_values" => [ "succeeded" ],
                    "failed_values" => [ "failed" ] },
      "result" => { "result_url_path" => "output.url", "content_types" => [ "image/png" ] },
      "result_hosts" => [ "files.acme-cdn.com" ],
      "poll_hint_seconds" => 60,
      "deadline_seconds" => 900
    }.freeze
    STATUS_URL = "https://api.example.com/v1/jobs/job-1"

    setup do
      resolve_hosts_publicly!
      project = create(:project, :standalone)
      @run = create(:workflow_run, :running, project: project, workflow: create(:workflow, scope: project))
      connector = create(:api_connector, scope: project, base_url: "https://api.example.com/v1")
      @operation = create(:api_operation, api_connector: connector, name: "generate", http_method: "POST", path: "/images",
                                          effect: "write", async_config: ASYNC)
      @step_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @run.workflow))
      stub_request(:post, "https://api.example.com/v1/images")
        .to_return(status: 202, body: { id: "job-1" }.to_json, headers: { "Content-Type" => "application/json" })
      Pipeline.start(step_run: @step_run, kind_config: { "target" => "rest_operation", "api_operation_id" => @operation.id,
                                                         "arguments" => {}, "effect" => "write" }, depends_on_step_ids: [])
      @job = ActionJob.sole
    end

    def answer(code: 200, **body)
      stub_request(:get, STATUS_URL).to_return(status: code, body: body.to_json, headers: { "Content-Type" => "application/json" })
    end

    def poll(job = @job.reload) = JobPoll.new(job).call

    test "a closed job reports its state without asking the provider" do
      @job.update!(state: "failed")

      assert_equal "failed", poll
      assert_not_requested :get, STATUS_URL
    end

    test "the provider's reported cost is not written over a call that is already closed" do
      @operation.update!(async_config: ASYNC.merge("result" => { "result_path" => "output", "cost_path" => "cost" }))
      call = ActionCall.sole
      call.finish!(outcome: "unknown", error: "closed")
      answer(status: "succeeded", output: "ok", cost: 9)

      poll

      assert_nil call.reload.reported_cost_cents
    end

    test "the provider's reported cost is recorded on a call that is still open" do
      @operation.update!(async_config: ASYNC.merge("result" => { "result_path" => "output", "cost_path" => "cost" }))
      answer(status: "succeeded", output: "ok", cost: 9)

      poll

      assert_equal 9, ActionCall.sole.reported_cost_cents
    end

    test "a poll inside the provider's hint does not ask again, and one after it does" do
      answer(status: "running")

      assert_equal "processing", poll
      assert_equal "processing", poll
      assert_requested :get, STATUS_URL, times: 1
      travel 61.seconds
      assert_equal "processing", poll
      assert_requested :get, STATUS_URL, times: 2
      assert_equal 2, @job.reload.polls
    end

    test "the hint never delays the verdict past the deadline" do
      answer(status: "running")
      poll
      travel 901.seconds

      assert_equal "timed_out", poll
      assert_requested :get, STATUS_URL, times: 2
    end

    test "a state that is neither done nor failed is plain running and resets the error count" do
      @job.update!(consecutive_poll_errors: 3)
      answer(status: "queued-at-provider")

      assert_equal "processing", poll
      assert_equal 0, @job.reload.consecutive_poll_errors
    end

    test "a done file is fetched by a job enqueued once, and the job keeps reporting processing" do
      answer(status: "succeeded", output: { url: "https://files.acme-cdn.com/a.png" })

      assert_enqueued_jobs(1, only: FetchResultJob) { assert_equal "processing", poll }
      assert_no_enqueued_jobs { assert_equal "processing", poll }
      assert_not_nil @job.reload.provider_done_at
    end

    test "a fetch that was never picked up is enqueued again after twice the download deadline" do
      answer(status: "succeeded", output: { url: "https://files.acme-cdn.com/a.png" })
      poll
      travel((2 * Rest::MediaDownloader::DEADLINE_SECONDS) - 5)

      assert_no_enqueued_jobs { poll }
      travel 10.seconds

      assert_enqueued_jobs(1, only: FetchResultJob) { assert_equal "processing", poll }
    end

    test "a timeout counts as one transient error, and a late poll after the step run is gone does not raise" do
      stub_request(:get, STATUS_URL).to_timeout
      late = ActionJob.find(@job.id)

      assert_equal "processing", poll
      assert_equal 1, @job.reload.consecutive_poll_errors
      @step_run.destroy!

      assert_equal "failed", JobPoll.new(late).call
    end

    test "a target that no longer exists fails the job instead of raising" do
      @job.update_columns(target_type: "gone_operation")

      assert_equal "failed", poll
      assert_match(/no longer available/, @job.reload.error)
    end

    test "a queued job waits as processing and times out at its deadline" do
      @step_run.update_columns(action_attempted_at: nil)
      @operation.api_connector.update!(rate_limit: { "requests" => 1, "per_seconds" => 3600 })
      RateLimiter.acquire(Connectors::RateLimit.new(key: "api_connector:#{@operation.api_connector.id}", requests: 1,
                                                    per_seconds: 3600, concurrency: nil))
      @job.update_columns(state: "queued", handle: nil, submitted_at: nil)

      assert_equal "processing", poll
      travel 901.seconds

      assert_equal "timed_out", poll
      assert_not_requested :get, STATUS_URL
    end

    test "a done file seen after the deadline is still fetched, not timed out" do
      travel 901.seconds
      answer(status: "succeeded", output: { url: "https://files.acme-cdn.com/a.png" })

      assert_enqueued_jobs(1, only: FetchResultJob) { assert_equal "processing", poll }
      assert_equal "processing", @job.reload.state
      assert_not_nil @job.provider_done_at
    end
  end
end
