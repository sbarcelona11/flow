# frozen_string_literal: true

require "test_helper"

# The marketing media example (P7 Task 10) installed from its package and run end to end against WebMock stubs: an
# async image, an approval, and a send that carries a public link to the image.
class Packages::MarketingMediaPostTest < ActionDispatch::IntegrationTest
  include CompositeHelper
  include ActiveJob::TestHelper

  TEMPLATES = Rails.root.join("test/fixtures/files/templates")
  JSON_TYPE = { "Content-Type" => "application/json" }.freeze
  PNG_BYTES = Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==").freeze
  IMAGES = "https://api.example.com/images/v1"
  VIDEOS = "https://api.example.com/videos/v1"
  POSTS = "https://api.example.com/social/v1/posts"

  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
    install_and_approve
    @steps = @workflow.steps.index_by(&:name)
    @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
  end

  def package(slug) = Templates::Package.from_directory(TEMPLATES.join(slug))

  def install_and_approve
    %w[image-provider video-provider social-publisher].each { |slug| record_version(package(slug)) }
    version = record_version(package("marketing-media-post"))
    secrets = %w[IMAGE_API_KEY VIDEO_API_KEY SOCIAL_TOKEN].to_h { |name| [ name, { "value" => "tok-#{name.downcase}" } ] }
    session = UserSession.start!(user: @user)
    result = Templates::Installer.new(package_version: version, user: @user, target: { project: @project }, idempotency_key: SecureRandom.hex(4),
                                      reviewer: Authoring::Review.web_reviewer(user_session: session), secret_bindings: secrets).apply
    Authoring::Review.approve!(result.created_records, user_session: session, project: @project,
                                                       expected_digests: result.created_records.to_h { |record| [ record, Authoring::Review.digest_for(record) ] })
    @workflow = @project.workflows.sole
  end

  def start(step_run, *depends)
    Actions::Pipeline.start(step_run: step_run, kind_config: step_run.step.kind_config, depends_on_step_ids: depends.map(&:id))
  end

  def step_run_for(name, **attributes) = create(:step_run, workflow_run: @run, step: @steps.fetch(name), **attributes)

  def poll(handle) = Actions::Pipeline.status(handle: { "tool_result_id" => handle })["state"]

  def write_post
    writer = step_run_for("Write the post", state: "completed")
    Actions::OutputWriter.write!(step_run: writer, name: "caption.md", payload: "Spring is here.")
    Actions::OutputWriter.write!(step_run: writer, name: "visual-prompt.md", payload: "A sunny meadow.")
  end

  def submit_image(image)
    submit = stub_request(:post, "#{IMAGES}/images").with(body: { prompt: "A sunny meadow." }, headers: { "Authorization" => "Bearer tok-image_api_key" })
               .to_return(status: 202, headers: JSON_TYPE, body: { id: "img-1" }.to_json)
    started = start(image, @steps.fetch("Write the post"))
    assert_requested submit
    handle = started.fetch("tool_result_id")
    stub_request(:get, "#{IMAGES}/jobs/img-1").to_return(status: 200, headers: JSON_TYPE,
                                                         body: { status: "succeeded", output: { url: "https://files.example.com/out.png" } }.to_json)
    stub_request(:get, "https://files.example.com/out.png").to_return(body: PNG_BYTES, headers: { "Content-Type" => "image/png" })
    [ started, handle ]
  end

  test "the marketing flow generates an image, waits for approval, and publishes a link the network can fetch" do
    write_post
    image = step_run_for("Generate the image")
    started, handle = submit_image(image)
    assert_equal "async", started["mode"]
    assert_enqueued_with(job: Actions::FetchResultJob) { assert_equal "processing", poll(handle) }
    assert_equal "processing", poll(handle)
    perform_enqueued_jobs
    assert_equal "completed", poll(handle)
    assert_equal({ "outcome" => "completed" }, Actions::Pipeline.finish(step_run: image, handle: { "tool_result_id" => handle }, stopped: nil,
                                                                        kind_config: image.step.kind_config))
    assert_equal PNG_BYTES, @run.workflow_run_assets.find_by!(name: "image.png").file.read

    published = nil
    publish = stub_request(:post, POSTS).with(headers: { "Authorization" => "Bearer tok-social_token" }) { |request| published = JSON.parse(request.body) }
                .to_return(status: 200, headers: JSON_TYPE, body: { id: "post-1" }.to_json)
    approve = @steps.fetch("Approve the post")
    wait = @steps.fetch("Wait until the publish time")

    refused = step_run_for("Publish")
    start(refused, approve, wait)
    assert_equal [ "failed", "action_not_approved" ], [ refused.reload.state, refused.error_category ]
    assert_equal 0, AssetLink.count
    assert_not_requested publish

    step_run_for("Approve the post", state: "completed")
    step_run_for("Wait until the publish time", state: "completed")
    post = step_run_for("Publish")
    assert_equal({ "mode" => "done", "outcome" => "completed" }, start(post, approve, wait))

    assert_requested publish
    assert_equal "Spring is here.", published["caption"]
    assert_match %r{\Ahttps?://.+/l/[A-Za-z0-9_-]{43}\z}, published["media_url"]
    get URI(published["media_url"]).path
    assert_response :success
    assert_equal PNG_BYTES, response.body
    assert_equal [ "write", "send" ], ActionCall.order(:id).pluck(:effect)
  end

  test "the video step is refused under its cap for a long video and queued over the provider's rate limit" do
    operation = ApiOperation.joins(:api_connector).find_by!(name: "generate_video")
    video = create(:step, workflow: @workflow, name: "Make the video", position: 9, kind: "action", budget_cents: 500,
                          kind_config: { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "write",
                                         "output_name" => "video.mp4", "arguments" => { "body" => { "duration_seconds" => 60 } } })
    submit = stub_request(:post, "#{VIDEOS}/videos").with(headers: { "Idempotency-Key" => /\S/ })
               .to_return(status: 202, headers: JSON_TYPE, body: { id: "vid-1" }.to_json)

    too_long = create(:step_run, workflow_run: @run, step: video)
    start(too_long)
    assert_equal [ "failed", "budget_exceeded" ], [ too_long.reload.state, too_long.error_category ]
    assert_not_requested submit

    video.update!(budget_cents: 1_000, kind_config: video.kind_config.merge("arguments" => { "body" => { "duration_seconds" => 20 } }))
    runs = create_list(:step_run, 3, workflow_run: @run, step: video)
    started = runs.map { |step_run| start(step_run.reload) }

    assert_equal [ 200 ], ActionCall.pluck(:estimated_cost_cents).uniq
    assert_equal %w[async async async], started.pluck("mode")
    assert_requested submit, times: 2
    assert_equal %w[processing processing queued], runs.map { |step_run| ActionJob.find_by!(step_run: step_run).state }
  end

  test "the installed workflow's file link points at the installed step's id" do
    publish = @steps.fetch("Publish")
    generate = @steps.fetch("Generate the image")

    assert_equal({ "$link" => "{{output:#{generate.id}:image.png}}", "ttl_seconds" => 3600, "purpose" => "social post" },
                 publish.kind_config.dig("arguments", "body", "media_url"))
    assert_equal "{{output:#{@steps.fetch('Write the post').id}:caption.md}}", publish.kind_config.dig("arguments", "body", "caption")
    assert_equal [ false ], TriggerBinding.where(workflow: @workflow).pluck(:enabled).uniq
  end
end
