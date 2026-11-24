# frozen_string_literal: true

require "test_helper"

# The use-case example packages (P6 Task 9, media examples P7 Task 10): an API package per external system and a workflow package per use case,
# all against api.example.com in the maintainers' own namespace. They go through the repository's CI, the installer, the
# review gate and the action pipeline exactly as a real package does.
class Templates::ExamplePackagesTest < ActiveSupport::TestCase
  include CompositeHelper

  TEMPLATES = Rails.root.join("test/fixtures/files/templates")
  NAMESPACE = "aixle-examples"
  API_PACKAGES = %w[projectx-api slack-api crm-api company-data-api invoicing-api linkedin-api image-provider video-provider social-publisher].freeze
  WORKFLOW_PACKAGES = %w[projectx-weekly-report lead-search monthly-invoicing marketing-text-post marketing-media-post].freeze
  DEPENDENCIES = { "projectx-weekly-report" => %w[projectx-api slack-api], "lead-search" => %w[company-data-api crm-api],
                   "monthly-invoicing" => %w[projectx-api invoicing-api], "marketing-text-post" => %w[linkedin-api],
                   "marketing-media-post" => %w[image-provider video-provider social-publisher] }.freeze

  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
  end

  def package(slug) = Templates::Package.from_directory(TEMPLATES.join(slug))

  def record_all
    API_PACKAGES.each { |slug| record_version(package(slug)) }
    WORKFLOW_PACKAGES.to_h { |slug| [ slug, record_version(package(slug)) ] }
  end

  def secret_bindings
    API_PACKAGES.flat_map { |slug| package(slug).secrets.pluck("name") }.to_h { |name| [ name, { "value" => "tok-#{name.downcase}" } ] }
  end

  def session = @session ||= UserSession.start!(user: @user)

  def install(version, project: @project)
    Templates::Installer.new(package_version: version, user: @user, target: { project: project }, idempotency_key: SecureRandom.hex(4),
                             reviewer: Authoring::Review.web_reviewer(user_session: session), secret_bindings: secret_bindings).apply
  end

  def approve_all(records)
    Authoring::Review.approve!(records, user_session: session, project: @project,
                                        expected_digests: records.to_h { |record| [ record, Authoring::Review.digest_for(record) ] })
  end

  def codes(workflow) = DataFlow::Check.for_workflow(workflow, project: @project).errors.map(&:code)

  test "every example passes the templates repository's CI" do
    root = Pathname(Dir.mktmpdir)
    root.join("namespaces.yaml").write("- { name: #{NAMESPACE}, display_name: Aixle examples, verified: true, owners: [aixle-examples] }\n")
    (API_PACKAGES + WORKFLOW_PACKAGES).each do |slug|
      target = root.join("templates", NAMESPACE, slug)
      FileUtils.mkdir_p(target.dirname)
      FileUtils.cp_r(TEMPLATES.join(slug), target)
    end

    assert_empty Templates::RepositoryValidator.call(root: root)
  ensure
    FileUtils.rm_rf(root)
  end

  test "every example calls api.example.com and nothing else, with no credential in it" do
    (API_PACKAGES + WORKFLOW_PACKAGES).each do |slug|
      text = package(slug).then { |pkg| [ pkg.definition.to_json, *pkg.files.values ].join("\n") }
      hosts = text.scan(%r{https?://([^/"\s\\]+)}).flatten.uniq

      assert_equal [], hosts - %w[api.example.com files.example.com], slug
      assert_equal NAMESPACE, package(slug).namespace
    end
  end

  test "a workflow package pins the digest of each API package it depends on" do
    DEPENDENCIES.each do |slug, dependencies|
      pinned = package(slug).dependencies.to_h { |dependency| [ dependency[:ref], dependency[:digest] ] }

      assert_equal dependencies.to_h { |name| [ "#{NAMESPACE}/#{name}@1", package(name).digest ] }, pinned, slug
    end
  end

  test "the API packages hold the effects the use cases need" do
    effects = API_PACKAGES.to_h { |slug| [ slug, package(slug).api_connectors.flat_map { |c| c["operations"].pluck("effect") }.sort ] }

    assert_equal({ "projectx-api" => %w[read read], "slack-api" => %w[send], "crm-api" => %w[read write], "company-data-api" => %w[read],
                   "invoicing-api" => %w[irreversible], "linkedin-api" => %w[send], "image-provider" => %w[write],
                   "video-provider" => %w[write], "social-publisher" => %w[send] }, effects)
  end

  WORKFLOW_PACKAGES.each do |slug|
    test "#{slug} installs into an empty project for review, waits for approval and validates once approved" do
      version = record_all.fetch(slug)

      result = install(version)

      workflow = @project.workflows.sole
      actions = workflow.steps.where(kind: "action").count
      assert_equal [ "target_awaiting_review" ] * actions, codes(workflow)
      assert_equal [ false ], result.created_records.map(&:enabled).uniq
      assert_equal DEPENDENCIES.fetch(slug).size, @project.template_installs.where.not(required_by: nil).count

      approve_all(result.created_records)

      assert_empty codes(workflow)
      assert_equal [ true ], result.created_records.map { |record| record.reload.enabled }.uniq
      blocks = ModuleDefinition.for_project(@project).where(kind: "block")
      assert_equal [ "valid" ], blocks.map { |block| Modules::Registry.new(@project).block("#{block.namespace}/#{block.slug}@#{block.version}").status }.uniq
      triggers = TriggerBinding.where(workflow: workflow)
      assert_equal [ false ], triggers.map(&:enabled).uniq
    end
  end

  test "the ProjectX weekly report runs its REST steps against stubs, and Slack only after the approval" do
    result = install(record_all.fetch("projectx-weekly-report"))
    approve_all(result.created_records)
    workflow = @project.workflows.sole
    steps = workflow.steps.index_by(&:name)
    run = create(:workflow_run, :running, project: @project, workflow: workflow, user: @user)
    reports = stub_request(:get, "https://api.example.com/projectx/v1/reports").with(query: { limit: "50" }, headers: { "Authorization" => "Bearer tok-projectx_token" })
                .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: [ { id: "r1", title: "Sprint 12" } ].to_json)
    slack = stub_request(:post, "https://api.example.com/slack/api/chat.postMessage")
              .with(body: { channel: "#weekly-report", text: "Sprint 12 shipped." })
              .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: { ok: true }.to_json)

    fetch = create(:step_run, workflow_run: run, step: steps.fetch("Fetch reports"))
    start = ->(step_run, *depends) { Actions::Pipeline.start(step_run: step_run, kind_config: step_run.step.kind_config, depends_on_step_ids: depends.map(&:id)) }
    assert_equal({ "mode" => "done", "outcome" => "completed" }, start.call(fetch))
    assert_requested reports
    assert_equal [ { "id" => "r1", "title" => "Sprint 12" } ], JSON.parse(run.workflow_run_assets.sole.file.read)

    summary = create(:step_run, :completed, workflow_run: run, step: steps.fetch("Summarise"))
    Actions::OutputWriter.write!(step_run: summary, name: "summary.md", payload: "Sprint 12 shipped.")
    refused = create(:step_run, workflow_run: run, step: steps.fetch("Post to Slack"))
    start.call(refused, steps.fetch("Approve the post"))
    assert_equal [ "failed", "action_not_approved" ], [ refused.reload.state, refused.error_category ]
    assert_not_requested slack

    create(:step_run, :completed, workflow_run: run, step: steps.fetch("Approve the post"))
    post = create(:step_run, workflow_run: run, step: steps.fetch("Post to Slack"))
    assert_equal({ "mode" => "done", "outcome" => "completed" }, start.call(post, steps.fetch("Approve the post")))
    assert_requested slack
  end
end
