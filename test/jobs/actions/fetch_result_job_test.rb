# frozen_string_literal: true

require "test_helper"

module Actions
  class FetchResultJobTest < ActiveJob::TestCase
    ASYNC = {
      "handle" => { "body_path" => "id" },
      "status" => { "path" => "/jobs/{handle}", "state_path" => "status", "done_values" => [ "succeeded" ],
                    "failed_values" => [ "failed" ] },
      "result" => { "result_url_path" => "output.url", "content_types" => [ "image/png" ] },
      "result_hosts" => [ "files.acme-cdn.com" ],
      "deadline_seconds" => 900
    }.freeze
    PNG_BYTES = Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==").freeze
    STATUS_URL = "https://api.example.com/v1/jobs/job-1"
    FILE_URL = "https://files.acme-cdn.com/out.png"

    setup do
      resolve_hosts_publicly!
      project = create(:project, :standalone)
      @run = create(:workflow_run, :running, project: project, workflow: create(:workflow, scope: project))
      connector = create(:api_connector, scope: project, name: "Imagen", base_url: "https://api.example.com/v1")
      @operation = create(:api_operation, api_connector: connector, name: "generate", http_method: "POST", path: "/images",
                                          effect: "write", async_config: ASYNC)
      @step_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @run.workflow))
      @config = { "target" => "rest_operation", "api_operation_id" => @operation.id, "arguments" => {}, "effect" => "write",
                  "output_name" => "image.png" }
      stub_request(:post, "https://api.example.com/v1/images")
        .to_return(status: 202, body: { id: "job-1" }.to_json, headers: { "Content-Type" => "application/json" })
      stub_request(:get, STATUS_URL).to_return(status: 200, headers: { "Content-Type" => "application/json" },
                                               body: { status: "succeeded", output: { url: FILE_URL } }.to_json)
      @handle = Pipeline.start(step_run: @step_run, kind_config: @config, depends_on_step_ids: [])["tool_result_id"]
      @job = ActionJob.sole
      @job.update!(provider_done_at: Time.current, fetch_enqueued_at: Time.current)
    end

    def finish = Pipeline.finish(step_run: @step_run, handle: { "tool_result_id" => @handle }, stopped: nil, kind_config: @config)

    test "stores the file as the step's run asset and completes the job" do
      stub_request(:get, FILE_URL).to_return(body: PNG_BYTES, headers: { "Content-Type" => "image/png" })

      FetchResultJob.perform_now(@job.id)

      asset = @run.workflow_run_assets.sole
      assert_equal [ "image.png", "image/png", @step_run.id ], [ asset.name, asset.content_type, asset.produced_by_step_run_id ]
      assert_equal [ "completed", asset.id ], @job.reload.slice(:state, :workflow_run_asset_id).values
    end

    test "a job that timed out while downloading keeps no asset" do
      stub_request(:get, FILE_URL).to_return do
        ActionJob.where(id: @job.id).update_all(state: "timed_out")
        { body: PNG_BYTES, headers: { "Content-Type" => "image/png" } }
      end

      FetchResultJob.perform_now(@job.id)

      assert_equal 0, @run.workflow_run_assets.count
      assert_equal [ "timed_out", nil ], @job.reload.slice(:state, :workflow_run_asset_id).values
    end

    test "a download failure fails the job with the reason, and the call is recorded as succeeded at finish" do
      stub_request(:get, FILE_URL).to_return(status: 404)

      FetchResultJob.perform_now(@job.id)

      assert_equal "failed", @job.reload.state
      assert_match(/Imagen finished, but its file could not be fetched: .*404/, @job.error)
      assert_equal({ "outcome" => "failed" }, finish)
      assert_equal [ "failed", "action_failed" ], [ @step_run.reload.state, @step_run.error_category ]
      assert_equal "succeeded", ActionCall.sole.outcome
      assert_equal 0, @run.workflow_run_assets.count
    end

    test "a download failure that quotes a link URL keeps the URL out of the job row" do
      url = "https://flow.example.com/l/#{SecureRandom.urlsafe_base64(32)}"
      stub_request(:get, FILE_URL).to_return(status: 404, body: "no such file for #{url}")

      FetchResultJob.perform_now(@job.id)

      assert_equal "failed", @job.reload.state
      assert_not_includes @job.error, url.split("/l/").last
    end

    test "an unexpected error while storing fails the job with a clear message instead of looping" do
      @job.update!(kind_config: @config.merge("output_name" => "../escape.png"))
      stub_request(:get, FILE_URL).to_return(body: PNG_BYTES, headers: { "Content-Type" => "image/png" })

      FetchResultJob.perform_now(@job.id)

      assert_equal "failed", @job.reload.state
      assert_match(/finished, but its result could not be fetched or stored/, @job.error)
      assert_equal 0, @run.workflow_run_assets.count
    end

    test "a job that is already closed is left alone and nothing is fetched" do
      @job.update!(state: "failed", error: "earlier")

      FetchResultJob.perform_now(@job.id)

      assert_equal [ "failed", "earlier" ], @job.reload.slice(:state, :error).values
      assert_not_requested :get, FILE_URL
      assert_not_requested :get, STATUS_URL
    end

    test "a job that was deleted is ignored" do
      assert_nothing_raised { FetchResultJob.perform_now(0) }
    end

    test "a job cancelled during the download discards the file and writes no asset" do
      stub_request(:get, FILE_URL).to_return do
        Pipeline.finish(step_run: @step_run, handle: { "tool_result_id" => @handle }, stopped: "cancelled", kind_config: @config)
        { body: PNG_BYTES, headers: { "Content-Type" => "image/png" } }
      end

      FetchResultJob.perform_now(@job.id)

      assert_equal 0, @run.workflow_run_assets.count
      assert_equal [ "failed", nil ], @job.reload.slice(:state, :workflow_run_asset_id).values
    end

    test "no transaction is open while the file downloads, so a finish never waits on it" do
      open_during = nil
      baseline = ActiveRecord::Base.connection.open_transactions
      stub_request(:get, FILE_URL).to_return do
        open_during = ActiveRecord::Base.connection.open_transactions
        { body: PNG_BYTES, headers: { "Content-Type" => "image/png" } }
      end

      FetchResultJob.perform_now(@job.id)

      assert_equal baseline, open_during
      assert_equal "completed", @job.reload.state
    end

    test "two fetch jobs do not download twice" do
      stub_request(:get, FILE_URL).to_return do
        FetchResultJob.perform_now(@job.id)
        { body: PNG_BYTES, headers: { "Content-Type" => "image/png" } }
      end

      FetchResultJob.perform_now(@job.id)

      assert_requested :get, FILE_URL, times: 1
      assert_equal 1, @run.workflow_run_assets.count
    end

    test "a claim that outlived its lease can be taken again" do
      @job.update!(fetch_enqueued_at: Time.current + 5.minutes)
      stub_request(:get, FILE_URL).to_return(body: PNG_BYTES, headers: { "Content-Type" => "image/png" })

      FetchResultJob.perform_now(@job.id)
      assert_predicate @job.reload, :open?
      assert_not_requested :get, FILE_URL

      travel 13.minutes
      FetchResultJob.perform_now(@job.id)

      assert_equal "completed", @job.reload.state
    end
  end
end
