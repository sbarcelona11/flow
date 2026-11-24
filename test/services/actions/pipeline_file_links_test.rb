# frozen_string_literal: true

require "test_helper"

module Actions
  class PipelineFileLinksTest < ActiveJob::TestCase
    JSON_TYPE = { "Content-Type" => "application/json" }.freeze
    POSTS = "https://api.example.com/social/posts"
    LIVE_URL = %r{https?://[^/]+/l/[A-Za-z0-9_-]{43}\z}

    setup do
      resolve_hosts_publicly!
      @company = create(:company)
      @user = create(:user, company: @company)
      @project = create(:project, company: @company, owner: @user)
      @workflow = create(:workflow, scope: @project, name: "Marketing")
      @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
      @producer = create(:step, workflow: @workflow, name: "Render")
      @connector = create(:api_connector, scope: @project, name: "Social", base_url: "https://api.example.com")
      @operation = create(:api_operation, api_connector: @connector, name: "publish", http_method: "POST", path: "/social/posts",
                                          effect: "write")
      @step_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow, name: "Post"))
      @image = write_output("image.png")
    end

    def write_output(name)
      producer_run = @run.step_runs.find_by(step: @producer) || create(:step_run, :completed, workflow_run: @run, step: @producer)
      OutputWriter.write!(step_run: producer_run, name: name, payload: "PNGBYTES")
    end

    def link(token = "{{output:#{@producer.id}:image.png}}", **options) = { "$link" => token }.merge(options.stringify_keys)

    def config(arguments = { "body" => { "media_url" => link } }, operation: @operation, effect: "write")
      { "target" => "rest_operation", "api_operation_id" => operation.id, "arguments" => arguments, "effect" => effect }
    end

    def start(step_run = @step_run, depends_on: [], **options)
      Pipeline.start(step_run: step_run, kind_config: config(**options), depends_on_step_ids: depends_on)
    end

    def new_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow))

    def sent_urls = WebMock::RequestRegistry.instance.requested_signatures.hash.keys.filter_map { |sig| sig.body.to_s[%r{https?://[^"]+/l/[A-Za-z0-9_-]{43}}] }

    def capture_log
      io = StringIO.new
      logger = ActiveSupport::Logger.new(io)
      Rails.logger.broadcast_to(logger)
      yield
      io.string
    ensure
      Rails.logger.stop_broadcasting_to(logger)
    end

    def stored_everywhere
      [ ActionCall.all.map(&:attributes), StepRun.all.map(&:attributes), ActionJob.all.map(&:attributes),
        WorkflowRunAsset.all.map { |asset| asset.file&.read }, Audit.all.map(&:attributes) ].to_json
    end

    def assert_refused(step_run, category = "action_invalid_arguments")
      step_run.reload
      assert_equal [ "failed", category ], [ step_run.state, step_run.error_category ]
      assert_nil step_run.action_attempted_at
      assert_equal 0, ActionCall.count
      assert_equal 0, AssetLink.count
      assert_not_requested :post, POSTS
    end

    test "the link is minted only when the call is sent and the provider receives a live URL" do
      publish = stub_request(:post, POSTS).with { |req| JSON.parse(req.body)["media_url"].match?(LIVE_URL) }
                                          .to_return(status: 200, headers: JSON_TYPE, body: { id: "p1" }.to_json)
      @operation.update!(effect: "send")

      assert_no_difference("AssetLink.count") { start(effect: "send") }
      assert_equal "action_not_approved", @step_run.reload.error_category
      assert_equal 0, AssetLink.count
      assert_not_requested :post, POSTS

      approval = create(:step, workflow: @workflow, kind: "approval", kind_config: { "timeout_seconds" => 3600 })
      create(:step_run, :completed, workflow_run: @run, step: approval)
      run = new_run
      start(run, depends_on: [ approval.id ], effect: "send")

      assert_requested publish
      link = AssetLink.sole
      assert_equal [ @image.id, run.id, @user.id, "Marketing · #{run.step.name}" ],
                   [ link.workflow_run_asset_id, link.step_run_id, link.created_by_id, link.purpose ]
      assert_in_delta 1.hour.from_now, link.expires_at, 5
    end

    test "the URL appears in no action call, output, step error, job, audit row or log, and the digest hides it" do
      stub_request(:post, POSTS).to_return { |req| { status: 200, headers: JSON_TYPE, body: { "echo" => JSON.parse(req.body)["media_url"] }.to_json } }

      log = capture_log { start }
      url = sent_urls.first
      assert_match LIVE_URL, url

      assert_not_includes stored_everywhere, url
      assert_not_includes stored_everywhere, url.split("/l/").last
      assert_not_includes log, url.split("/l/").last
      result = @run.workflow_run_assets.find_by(name: "result.json")
      assert_equal({ "echo" => AssetLink::REDACTED }, JSON.parse(result.file.read))
      placeholder = "https://#{Settings.domain}/l/pending-1"
      assert_equal ActionCall.digest("body" => { "media_url" => placeholder }), ActionCall.sole.arguments_digest
    end

    test "a provider error that quotes the URL is redacted in the step error and the call, and the link is revoked" do
      stub_request(:post, POSTS).to_return { |req| { status: 400, body: "cannot fetch #{JSON.parse(req.body)['media_url']}" } }

      log = capture_log { start }
      url = sent_urls.first

      assert_equal [ "failed", "action_failed" ], [ @step_run.reload.state, @step_run.error_category ]
      assert_includes @step_run.error_message, AssetLink::REDACTED
      assert_not_includes stored_everywhere, url
      assert_not_includes log, url.split("/l/").last
      assert_equal "failed", ActionCall.sole.outcome
      assert_nil AssetLink.live.first, "a link whose call was refused is revoked"
      assert_not_nil AssetLink.sole.revoked_at
    end

    def token_of(url) = url.split("/l/").last

    def assert_error_hides_token(step_run, url)
      assert_equal "action_failed", step_run.reload.error_category
      assert_not_includes stored_everywhere, token_of(url)
      assert_not_includes step_run.error_message, token_of(url)
    end

    test "a provider error that echoes the URL-encoded query, a JSON-escaped URL or a cut-off URL is redacted" do
      @operation.update!(http_method: "GET", path: "/social/posts", effect: "read")
      read = { "query" => { "media_url" => link } }
      bodies = {
        "encoded" => ->(req) { "bad request: #{req.uri.query}" },
        "escaped" => ->(req) { %({"error":"#{Addressable::URI.unencode(req.uri.query.to_s[/media_url=([^&]+)/, 1]).gsub('/') { '\\/' }}"}) },
        "truncated" => ->(req) { ("x" * 470) + Addressable::URI.unencode(req.uri.query.to_s[/media_url=([^&]+)/, 1]) }
      }
      bodies.each do |name, body|
        stub_request(:get, POSTS).with(query: hash_including({})).to_return { |req| { status: 400, body: body.call(req) } }
        run = new_run
        Pipeline.start(step_run: run, kind_config: config(read, effect: "read"), depends_on_step_ids: [])
        url = WebMock::RequestRegistry.instance.requested_signatures.hash.keys.last.uri.query[/media_url=([^&]+)/, 1]

        assert_equal "action_failed", run.reload.error_category, name
        assert_not_includes stored_everywhere, token_of(CGI.unescape(url)), name
      end
    end

    test "the exact token the pipeline minted is scrubbed even where the provider echoes it bare" do
      stub_request(:post, POSTS).to_return { |req| { status: 400, body: "bad id #{JSON.parse(req.body)['media_url'].split('/l/').last}" } }

      start

      assert_equal "action_failed", @step_run.reload.error_category
      assert_not_includes stored_everywhere, token_of(sent_urls.first)
    end

    test "another argument that looks like a link path does not turn a successful call into an unknown one" do
      stub_request(:post, POSTS).to_return(status: 200, headers: JSON_TYPE, body: { id: "p1" }.to_json)

      Pipeline.start(step_run: @step_run, depends_on_step_ids: [],
                     kind_config: config({ "body" => { "u" => link, "path" => "/l/abcdefghijklmnopqrstu", "site" => "https://t.co/l/abcdefghijklmnopqrstuv" } }))

      assert_equal "completed", @step_run.reload.state
    end

    test "a run started by an impersonated session never mints: it fails before anything is sent" do
      stub_request(:post, POSTS)
      @run.update_columns(impersonated: true)

      start

      assert_refused(@step_run)
      assert_match(/impersonated session/, @step_run.error_message)
    end

    test "the mint itself refuses an impersonated run, whatever path reached it" do
      _, pending = FileLinks.prepare({ "u" => link }, workflow_run: @run, project: @project)
      @run.update_columns(impersonated: true)

      assert_raises(FileLinks::MintFailed) { FileLinks.mint!({ "u" => "x" }, pending, step_run: @step_run) }
      assert_equal 0, AssetLink.count
    end

    test "a run enqueued during an impersonated session is marked, whichever path enqueued it, and a normal one is not" do
      admin = create(:user, :admin, company: @company)
      create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
      create(:agent_credential, user: @user, company: @company)
      enqueue = -> { WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :api, mode: :non_interactive) }

      assert_not enqueue.call.impersonated?
      Current.user_session = UserSession.start!(user: @user, impersonator: admin)
      assert enqueue.call.impersonated?
    ensure
      Current.reset
    end

    def asset_link_config
      asset = create(:asset, scope: @project, created_by: @user)
      config({ "body" => { "u" => { "$link" => "{{asset:#{asset.id}}}" } } })
    end

    def link_workflow_start(parent_run)
      workflow = create(:workflow, scope: @project)
      step = create(:step, workflow: workflow, position: 1, allow_non_interactive: true)
      create(:agent_credential, user: @user, company: @company)
      parent_step = create(:step_run, workflow_run: parent_run, step: create(:step, workflow: @workflow))
      session = create(:terminal_session, :running, :agent_session, user: @user, project: @project, mode: "non_interactive", initial_prompt: "go")
      parent_step.update!(terminal_session: session)
      mock_workflow_execution_start
      result = PersonalTools::TriggerWorkflow.new(params: { project_id: @project.id, workflow_id: workflow.id, mode: "non_interactive" },
                                                  user: @user, session: session.reload).execute
      run = WorkflowRun.find(JSON.parse(result[:stdout])["run_id"])
      [ run, create(:step_run, workflow_run: run, step: step) ]
    end

    test "a run an agent of an impersonated run triggers is flagged too, and its links are refused" do
      stub_request(:post, POSTS)
      @run.update_columns(impersonated: true)

      run, step_run = link_workflow_start(@run)
      Pipeline.start(step_run: step_run, kind_config: asset_link_config, depends_on_step_ids: [])

      assert run.impersonated?
      assert_refused(step_run)
      assert_match(/impersonated session/, step_run.error_message)
    end

    test "a run an agent of a normal run triggers is not flagged and its link mints" do
      stub_request(:post, POSTS).to_return(status: 200, headers: JSON_TYPE, body: "{}")

      run, step_run = link_workflow_start(@run)
      Pipeline.start(step_run: step_run, kind_config: asset_link_config, depends_on_step_ids: [])

      assert_not run.impersonated?
      assert_equal 1, AssetLink.where(step_run: step_run).count
    end

    test "a malformed lifetime fails the step as failed, not unknown, and sends nothing" do
      stub_request(:post, POSTS)

      Pipeline.start(step_run: @step_run, kind_config: config({ "body" => { "u" => link(ttl_seconds: "soon") } }), depends_on_step_ids: [])

      assert_refused(@step_run)
    end

    test "a refused step never mints: an output the run never wrote" do
      stub_request(:post, POSTS)
      run = new_run

      Pipeline.start(step_run: run, kind_config: config({ "body" => { "u" => link("{{output:#{@producer.id}:missing.png}}") } }),
                     depends_on_step_ids: [])

      assert_refused(run)
      assert_match(/missing\.png of Render isn't available: the step wrote no file with that name/, run.error_message)
    end

    test "an asset of another project or another company is refused with a named reason" do
      stub_request(:post, POSTS)
      other_project = create(:project, company: @company, owner: @user)
      other_company = create(:project, :standalone)
      [ other_project, other_company ].each do |project|
        foreign = create(:asset, scope: project, created_by: @user)
        run = new_run
        Pipeline.start(step_run: run, kind_config: config({ "body" => { "u" => link("{{asset:#{foreign.id}}}") } }), depends_on_step_ids: [])

        assert_refused(run)
        assert_equal "The file {{asset:#{foreign.id}}} can't be linked: the file was deleted or is not an active file of this project.",
                     run.error_message
      end
    end

    test "a deleted or inactive asset of the project is refused" do
      stub_request(:post, POSTS)
      deleted = create(:asset, scope: @project, created_by: @user, deleted_at: Time.current)
      pending = create(:asset, scope: @project, created_by: @user, status: "pending_review")
      [ deleted, pending ].each do |asset|
        run = new_run
        Pipeline.start(step_run: run, kind_config: config({ "body" => { "u" => link("{{asset:#{asset.id}}}") } }), depends_on_step_ids: [])

        assert_refused(run)
      end
    end

    test "a project asset is linked and the lifetime from the step is used" do
      stub_request(:post, POSTS).to_return(status: 200, headers: JSON_TYPE, body: "{}")
      asset = create(:asset, scope: @project, created_by: @user)
      create(:asset_version, asset: asset, uploaded_by: @user, file: AssetFileUploader.upload(StringIO.new("hi"), :store))

      Pipeline.start(step_run: @step_run, kind_config: config({ "body" => { "u" => link("{{asset:#{asset.id}}}", ttl_seconds: 7200, purpose: "Reel") } }),
                     depends_on_step_ids: [])

      link = AssetLink.sole
      assert_equal [ asset.id, "Reel" ], [ link.asset_id, link.purpose ]
      assert_in_delta 2.hours.from_now, link.expires_at, 5
    end

    test "a link never loads the file as text" do
      stub_request(:post, POSTS).to_return(status: 200, headers: JSON_TYPE, body: "{}")
      producer_run = @run.step_runs.find_by(step: @producer)
      huge = @run.workflow_run_assets.create!(name: "huge.mp4", produced_by_step_run: producer_run, content_type: "video/mp4",
                                              file_size: 20.megabytes)

      Pipeline.start(step_run: @step_run, kind_config: config({ "body" => { "u" => link("{{output:#{@producer.id}:huge.mp4}}") } }),
                     depends_on_step_ids: [])

      assert_equal "completed", @step_run.reload.state
      assert_equal huge.id, AssetLink.sole.workflow_run_asset_id
    end

    test "an action that is retried after it was sent mints no second link and sends nothing" do
      stub_request(:post, POSTS).to_return(status: 200, headers: JSON_TYPE, body: "{}")
      start
      start

      assert_equal 1, AssetLink.count
      assert_requested :post, POSTS, times: 1
    end

    test "a read action started again revokes the earlier link and keeps one live link" do
      @operation.update!(http_method: "GET", path: "/social/posts", effect: "read")
      stub_request(:get, POSTS).with(query: hash_including({})).to_return(status: 200, headers: JSON_TYPE, body: "{}")
      read = { "query" => { "media_url" => link } }
      Pipeline.start(step_run: @step_run, kind_config: config(read, effect: "read"), depends_on_step_ids: [])
      @step_run.update_columns(state: "running")
      Pipeline.start(step_run: @step_run, kind_config: config(read, effect: "read"), depends_on_step_ids: [])

      assert_equal 2, AssetLink.count
      assert_equal 1, AssetLink.live.count
    end

    test "an unknown outcome after the send keeps the link live and never resends" do
      stub_request(:post, POSTS).to_raise(Net::ReadTimeout)

      start
      start

      assert_equal "action_outcome_unknown", @step_run.reload.error_category
      assert_equal 1, AssetLink.live.count
      assert_requested :post, POSTS, times: 1
    end

    test "a failed mint fails the step before anything is sent and closes the call" do
      stub_request(:post, POSTS)
      AssetLink.stubs(:mint!).raises(ActiveRecord::RecordInvalid.new(AssetLink.new))

      start

      assert_equal [ "failed", "action_failed" ], [ @step_run.reload.state, @step_run.error_category ]
      assert_match(/A file link could not be created/, @step_run.error_message)
      assert_equal [ "failed" ], ActionCall.pluck(:outcome)
      assert_not_requested :post, POSTS
    end

    test "a queued job mints at submit time, not at queue time" do
      @connector.update!(rate_limit: { "requests" => 1, "per_seconds" => 60 })
      stub_request(:post, POSTS).to_return(status: 200, headers: JSON_TYPE, body: "{}")
      first = new_run
      second = new_run
      start(first)
      assert_equal 1, AssetLink.count

      queued = Pipeline.start(step_run: second, kind_config: config, depends_on_step_ids: [])

      assert_equal 1, AssetLink.count
      assert_equal 0, AssetLink.where(step_run: second).count
      job = ActionJob.find_by!(step_run: second)
      assert_equal "queued", job.state
      assert_not_includes job.kind_config.to_json, "/l/"
      assert_includes job.kind_config.to_json, "$link"

      travel 61.seconds
      Pipeline.status(handle: { "tool_result_id" => queued["tool_result_id"] })

      assert_equal 1, AssetLink.where(step_run: second).count
      assert_requested :post, POSTS, times: 2
      assert_not_includes stored_everywhere, sent_urls.last.split("/l/").last
    end

    ASYNC = {
      "handle" => { "body_path" => "id" },
      "status" => { "path" => "/jobs/{handle}", "state_path" => "status", "done_values" => [ "succeeded" ],
                    "failed_values" => [ "failed" ], "error_path" => "error" },
      "result" => { "result_path" => "output" }, "deadline_seconds" => 900
    }.freeze

    def async_start
      @operation.update!(async_config: ASYNC)
      stub_request(:post, POSTS).to_return(status: 202, headers: JSON_TYPE, body: { id: "job-1" }.to_json)
      handle = start["tool_result_id"]
      [ handle, sent_urls.first ]
    end

    def finish(handle) = Pipeline.finish(step_run: @step_run, handle: { "tool_result_id" => handle }, stopped: nil, kind_config: config)

    test "an async job's status error and result that quote the URL are redacted before they are stored" do
      handle, url = async_start
      stub_request(:get, "https://api.example.com/jobs/job-1").to_return(status: 200, headers: JSON_TYPE,
                                                                          body: { status: "failed", error: "cannot fetch #{url}" }.to_json)

      Pipeline.status(handle: { "tool_result_id" => handle })
      finish(handle)

      assert_includes ActionJob.sole.error, AssetLink::REDACTED
      assert_not_includes stored_everywhere, url.split("/l/").last
    end

    test "an async job's result that quotes the URL is redacted in the stored output" do
      handle, url = async_start
      stub_request(:get, "https://api.example.com/jobs/job-1").to_return(status: 200, headers: JSON_TYPE,
                                                                          body: { status: "succeeded", output: { "seen" => url } }.to_json)

      Pipeline.status(handle: { "tool_result_id" => handle })
      assert_equal({ "outcome" => "completed" }, finish(handle))

      assert_not_includes stored_everywhere, url.split("/l/").last
      assert_equal({ "seen" => AssetLink::REDACTED }, JSON.parse(@run.workflow_run_assets.find_by(name: "result.json").file.read))
    end

    test "a link in a Wrapper action's arguments is refused" do
      tool = create(:tool, scope: @project)
      run = new_run

      Pipeline.start(step_run: run, kind_config: { "target" => "wrapper", "tool_id" => tool.id, "effect" => "write",
                                                   "arguments" => { "file" => link } }, depends_on_step_ids: [])

      assert_equal "action_invalid_arguments", run.reload.error_category
      assert_equal 0, AssetLink.count
    end
  end
end
