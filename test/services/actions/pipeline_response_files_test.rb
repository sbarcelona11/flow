# frozen_string_literal: true

require "test_helper"

module Actions
  class PipelineResponseFilesTest < ActiveJob::TestCase
    PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    JPEG = Base64.strict_encode64("\xFF\xD8\xFF\xE0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xFF\xD9".b)
    GEMINI = { "data_path" => "candidates.0.content.parts.*.inlineData.data",
               "mime_path" => "candidates.0.content.parts.*.inlineData.mimeType",
               "content_types" => %w[image/png image/jpeg image/webp], "ai_generated" => true, "model_argument" => "path.model",
               "reason_paths" => %w[promptFeedback.blockReason candidates.0.finishReason] }.freeze
    ARGS = { "path" => { "model" => "gemini-2.5-flash-image" }, "body" => { "contents" => [ { "parts" => [ { "text" => "a cat" } ] } ] } }.freeze
    SCHEMA = { "type" => "object", "properties" => { "path" => { "type" => "object", "properties" => { "model" => { "type" => "string" } },
                                                                          "required" => [ "model" ] },
                                                     "body" => { "type" => "object" } }, "required" => [ "path" ] }.freeze

    setup do
      @project = create(:project, :standalone)
      @workflow = create(:workflow, scope: @project)
      @run = create(:workflow_run, :running, project: @project, workflow: @workflow)
      @connector = create(:api_connector, scope: @project, name: "Gemini", base_url: "https://api.example.com", rate_limit: nil)
      @operation = create(:api_operation, api_connector: @connector, name: "generate_image", http_method: "POST",
                                          path: "/v1beta/models/{model}:generateContent", effect: "write", input_schema: SCHEMA,
                                          response_files: [ GEMINI ], cost_cents: 4)
      @step_run = create_step_run
      stub_caller(answer)
    end

    def create_step_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow))

    def config
      { "target" => "rest_operation", "api_operation_id" => @operation.id, "effect" => "write", "output_name" => "image.png",
        "arguments" => ARGS }
    end

    def start(config = self.config, step_run: @step_run) = Pipeline.start(step_run: step_run, kind_config: config, depends_on_step_ids: [])

    def body(data: PNG, mime: "image/png")
      { "candidates" => [ { "content" => { "parts" => [ { "text" => "ok" }, { "inlineData" => { "mimeType" => mime, "data" => data } } ] } } ] }
    end

    def answer(data: PNG, mime: "image/png", structured: body(data: data, mime: mime))
      extracted = Rest::ResponseFiles.extract(structured, field: GEMINI, label: "Gemini",
                                                          provenance: Rest::ResponseFiles.provenance(@operation, ARGS))
      assert_nil extracted.error
      Rest::OperationCaller::Result.new(ok: true, structured: extracted.structured, file: extracted.file, status: 200)
    end

    def charged_failure(message)
      Rest::OperationCaller::Result.new(ok: false, error: message, status: 200, charged: true)
    end

    def stub_caller(result) = Rest::OperationCaller.stubs(:call).returns(result)

    def capture_log
      io = StringIO.new
      logger = ActiveSupport::Logger.new(io)
      originals = [ Rails.logger, ActiveRecord::Base.logger ]
      Rails.logger = ActiveRecord::Base.logger = logger
      yield
      io.string
    ensure
      Rails.logger, ActiveRecord::Base.logger = originals
    end

    test "the image is the step's output, with provenance" do
      assert_equal "done", start["mode"]

      asset = @step_run.reload.produced_workflow_run_assets.sole
      assert_equal [ "image.png", "image/png", 70 ], [ asset.name, asset.content_type, asset.file_size ]
      assert_equal({ "generated_by" => "Gemini / generate_image", "model" => "gemini-2.5-flash-image", "ai_generated" => true },
                   asset.provenance)
      assert_equal [ "completed", "succeeded", 4 ], [ @step_run.state, ActionCall.sole.outcome, ActionCall.sole.estimated_cost_cents ]
      assert_equal "Called Gemini · POST /v1beta/models/{model}:generateContent (write) in #{ActionCall.sole.duration_ms} ms", @step_run.step_note
    end

    test "the stored name is the step's own and the type is the sniffed one" do
      stub_caller(answer(data: JPEG, mime: "image/jpeg"))

      start

      asset = @step_run.reload.produced_workflow_run_assets.sole
      assert_equal [ "image.png", "image/jpeg" ], [ asset.name, asset.content_type ]
      assert_equal "\xFF\xD8\xFF".b, asset.file.read[0, 3]
    end

    test "the stored data is served as the sniffed type, not as the name's type" do
      stub_caller(answer(data: JPEG, mime: "image/jpeg"))

      start

      assert_equal "image/jpeg", @step_run.reload.produced_workflow_run_assets.sole.file.mime_type
    end

    test "no trace of the data in the call, the note, the output text or the log, whichever way the step ends" do
      hostile = Errno::ECONNRESET.new(PNG)
      scenarios = {
        "success" => -> { stub_caller(answer) },
        "charged failure" => -> { stub_caller(charged_failure("Gemini sent a file that looks like image/gif, not PNG, JPEG or WebP")) },
        "storage failure" => -> { MediaAsset.stubs(:write!).raises(Errno::ECONNRESET) },
        "unknown" => -> { Rest::OperationCaller.stubs(:call).raises(hostile) },
        "json name" => -> { stub_caller(answer) }
      }
      scenarios.each do |name, arrange|
        step_run = create_step_run
        arrange.call
        step_config = name == "json name" ? config.merge("output_name" => "result.json") : config

        log = capture_log { start(step_config, step_run: step_run) }

        call = ActionCall.find_by!(step_run: step_run)
        texts = [ call.attributes.to_json, step_run.reload.attributes.except("updated_at").to_json, log,
                  step_run.produced_workflow_run_assets.map { |asset| asset.attributes.except("provenance").to_json }.join ]
        texts.each { |text| assert_not_includes text, PNG[0, 40], name }
        assert_not_nil call.finished_at, name
      end
    end

    test "a refused image fails the step but counts as a made call" do
      stub_caller(charged_failure("Gemini sent a file that looks like image/gif, not PNG, JPEG or WebP"))

      start

      assert_equal [ "failed", "succeeded", 4 ], [ @step_run.reload.state, ActionCall.sole.outcome, ActionCall.sole.estimated_cost_cents ]
      assert_equal "Gemini sent a file that looks like image/gif, not PNG, JPEG or WebP", @step_run.error_message
      assert_equal "action_failed", @step_run.error_category
      assert_equal "Gemini sent a file that looks like image/gif, not PNG, JPEG or WebP", ActionCall.sole.error
      assert_empty @step_run.produced_workflow_run_assets
    end

    test "the decoded file is closed whatever the step does with it" do
      [ config, config.merge("output_name" => "result.json") ].each do |step_config|
        result = answer
        stub_caller(result)

        start(step_config, step_run: create_step_run)

        assert_predicate result.file.io, :closed?
      end
    end

    test "a failure that was not charged stays a failed call" do
      stub_caller(Rest::OperationCaller::Result.new(ok: false, error: "Gemini answered 400", status: 400))

      start

      assert_equal [ "failed", "failed" ], [ @step_run.reload.state, ActionCall.sole.outcome ]
    end

    test "a step that would save an image under a .json name fails and stores nothing" do
      start(config.merge("output_name" => "result.json"))

      assert_equal "This step would save its image as result.json. Rename the output to end in .png, .jpg, .jpeg or .webp.", @step_run.reload.error_message
      assert_equal [ "failed", "action_failed", "succeeded", 4, 0 ],
                   [ @step_run.state, @step_run.error_category, ActionCall.sole.outcome, ActionCall.sole.estimated_cost_cents,
                     WorkflowRunAsset.count ]
    end

    test "a file answer with Infinity in the rest of the structure ends normally" do
      structured = body.merge("score" => Float::INFINITY)

      stub_caller(answer(structured: structured))

      assert_equal "done", start["mode"]
      assert_equal "completed", @step_run.reload.state
    end

    test "a storage failure after the provider answered is a failed step with a counted call, and a retry does not send again" do
      MediaAsset.stubs(:write!).raises(Errno::ECONNRESET)

      start

      assert_equal [ "failed", "succeeded", 4, "The tool ran, but its output could not be saved." ],
                   [ @step_run.reload.state, ActionCall.sole.outcome, ActionCall.sole.estimated_cost_cents, @step_run.error_message ]
      Rest::OperationCaller.expects(:call).never
      start
      assert_equal [ 1, 0 ], [ ActionCall.count, WorkflowRunAsset.count ]
    end

    test "a retried start after the step completed neither sends nor stores again" do
      start
      Rest::OperationCaller.expects(:call).never

      assert_equal "done", start["mode"]

      assert_equal [ 1, 1, 4 ], [ ActionCall.count, WorkflowRunAsset.count, ActionCall.sole.estimated_cost_cents ]
    end

    test "a retried start after a crash before the answer ends unknown and does not send again" do
      killed = Class.new(Exception) # rubocop:disable Lint/InheritException
      Rest::OperationCaller.stubs(:call).raises(killed)
      assert_raises(killed) { start }
      assert_nil ActionCall.sole.outcome

      Rest::OperationCaller.expects(:call).never
      start

      call = ActionCall.sole
      assert_equal [ 1, 0, "unknown", "action_outcome_unknown" ], [ ActionCall.count, WorkflowRunAsset.count, call.outcome, @step_run.reload.error_category ]
      assert_match(/may already have run, so it was not sent again/, call.error)
    end

    test "a retried start after the answer was lost closes nothing twice and does not send again" do
      Rest::OperationCaller.stubs(:call).raises(Errno::ECONNRESET)
      start
      assert_equal "unknown", ActionCall.sole.outcome

      @step_run.update_columns(state: "running")
      Rest::OperationCaller.expects(:call).never
      start

      assert_equal [ 1, 0, "unknown" ], [ ActionCall.count, WorkflowRunAsset.count, ActionCall.sole.outcome ]
    end

    test "a budget below the image price refuses before sending" do
      @step_run.update!(budget_cents: 3)
      Rest::OperationCaller.expects(:call).never

      start

      assert_equal [ "failed", "budget_exceeded", 0, 0 ],
                   [ @step_run.reload.state, @step_run.error_category, ActionCall.count, WorkflowRunAsset.count ]
    end

    test "a queued image call that outlives the poll deadline ends unknown and is not resent" do
      @connector.update!(rate_limit: { "requests" => 1, "per_seconds" => 60 })
      start(step_run: create_step_run)
      queued = start
      assert_equal "queued", ActionJob.find_by!(step_run: @step_run).state

      travel 61.seconds
      Rest::OperationCaller.stubs(:call).raises(Actions::Pipeline::SubmitDeadline)
      Pipeline.status(handle: { "tool_result_id" => queued["tool_result_id"] })

      call = ActionCall.where(step_run: @step_run).sole
      assert_equal [ "unknown", 4 ], [ call.outcome, call.estimated_cost_cents ]
      assert_match(/did not answer within 20 seconds\. This action may have run\./, call.error)
      assert_equal [ "failed", true ], [ ActionJob.find_by!(step_run: @step_run).state, ActionJob.find_by!(step_run: @step_run).outcome_unknown ]
      Rest::OperationCaller.expects(:call).never
      assert_equal "failed", Pipeline.status(handle: { "tool_result_id" => queued["tool_result_id"] })["state"]
      start
      assert_equal 1, ActionCall.where(step_run: @step_run).count
    end
  end
end
