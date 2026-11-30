# frozen_string_literal: true

require "test_helper"

class Templates::SetupChecklistTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    create(:tool, :system, name: "board_add_comment")
    stub_mcp_servers_answering!
    package = Templates::Package.from_directory(Rails.root.join("test/fixtures/files/templates/dev-team-sdlc"))
    template = CatalogTemplate.new.assign_package(package, commit_sha: "a" * 40).tap(&:save!)
    result = Templates::Installer.new(catalog_template: template, user: @user, target: { company: @company },
                                      idempotency_key: "k",
                                      reviewer: Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))).apply
    @install = result.install
    @project = result.project
    @checklist = Templates::SetupChecklist.new(@install, user: @user)
  end

  def item(ref) = @install.setup_items.find_by!(ref: ref)
  def workflow = @project.workflows.sole

  test "adding a secret creates it and attaches it where the template referenced it" do
    @checklist.add_secret!(item("secret:SENTRY_TOKEN"), "tok-1")

    token = @project.config_items.find_by!(name: "SENTRY_TOKEN")
    assert_equal "tok-1", token.decrypted_value
    assert_includes workflow.reload.base_config_item_ids, token.id
    assert_equal "done", item("secret:SENTRY_TOKEN").status
  end

  test "a secret added on the project's config page is adopted on refresh" do
    token = @project.config_items.create!(name: "SENTRY_TOKEN", item_type: "secret", value: "tok-2")

    @checklist.refresh!

    assert_equal "done", item("secret:SENTRY_TOKEN").status
    assert_includes workflow.reload.base_config_item_ids, token.id
  end

  test "an integration connected elsewhere resolves its item on refresh" do
    create(:integration, company: @company, provider: :github, status: :active, connected_by: @user)

    @checklist.refresh!

    assert_equal "done", item("integration:github").status
  end

  test "attaching a repository adds it to the workflow that needs one" do
    repository = create(:repository, scope: @project, integration: create(:integration, company: @company))

    @checklist.attach_repository!(item("repository:app_repo"), repository.id)

    assert_equal [ repository.id ], workflow.reload.base_repository_ids
    assert_equal "done", item("repository:app_repo").status
  end

  test "a column trigger goes back to the template's auto mode only once every step runs on its own" do
    binding = ColumnWorkflowBinding.find(item("trigger:0").detail["trigger_id"])

    error = assert_raises(Templates::SetupChecklist::Error) { @checklist.activate_trigger!(item("trigger:0")) }
    assert_match(/turn on auto-run for these steps or make the trigger manual: Tech design, Implement/, error.message)
    assert_equal [ "manual", "pending" ], [ binding.reload.trigger_mode, item("trigger:0").status ]

    workflow.steps.each { |step| step.update!(allow_non_interactive: true) }
    @checklist.activate_trigger!(item("trigger:0"))

    assert_equal [ "auto", "done" ], [ binding.reload.trigger_mode, item("trigger:0").status ]
  end

  test "an unattended trigger on a workflow with manual steps is refused with the reason" do
    error = assert_raises(Templates::SetupChecklist::Error) { @checklist.activate_trigger!(item("trigger:1")) }

    assert_match(/enable auto-run on these steps first/, error.message)
    assert_equal false, TriggerBinding.find(item("trigger:1").detail["trigger_id"]).enabled # rubocop:disable Minitest/RefuteFalse
    assert_equal "pending", item("trigger:1").status
  end

  test "a v1 install's schedule trigger activates on the first call" do
    workflow.steps.each { |step| step.update!(allow_non_interactive: true) }

    @checklist.activate_trigger!(item("trigger:1"))

    assert TriggerBinding.find(item("trigger:1").detail["trigger_id"]).enabled
    assert_equal "done", item("trigger:1").status
  end

  test "an item can be dismissed, and an item of another install cannot be acted on" do
    @checklist.dismiss!(item("integration:github"))
    assert_equal "dismissed", item("integration:github").status

    other = create(:project, company: @company, owner: @user).template_installs.create!(
      installed_by: @user, namespace: "acme", slug: "x", version: 1, commit_sha: "b" * 40, package_digest: "d", idempotency_key: "other"
    )
    foreign = other.setup_items.create!(kind: "secret", ref: "secret:X", detail: { "name" => "X" })
    assert_raises(Templates::SetupChecklist::Error) { @checklist.add_secret!(foreign, "v") }
  end
end

class Templates::SetupChecklistCanvasTest < ActiveSupport::TestCase
  include CanvasTemplateHelper
  include PackageHelper

  setup do
    @scenario = WorkflowCanvasScenario.new.build
    @user = @scenario.user
    @company = @scenario.company
    canvas = build_canvas_workflow(@scenario)
    make_canvas_connector_oauth(canvas.connector)
    @target = create(:project, company: @company, owner: @user)
    resolve_hosts_publicly!
    @install = install_canvas_template!(@scenario, target: @target, reviewer_labels: { canvas.review.id => "Account manager" }).install
    @workflow = @target.workflows.sole
    @workflow.steps.each { |step| step.update!(allow_non_interactive: true) }
    @review = @workflow.steps.not_deleted.find_by!(kind: "approval")
    @installed_connector = ApiConnector.for_project(@target).find_by!(name: "Google Analytics 4")
    @member = create(:user, :employee, :onboarding_completed, company: @company)
    @target.add_collaborator(@member)
    @outsider = create(:user, :employee, :onboarding_completed)
  end

  def checklist = Templates::SetupChecklist.new(@install, user: @user)
  def item(kind) = @install.setup_items.reload.find_by!(kind: kind)

  def connect!(connector)
    cred = OauthCredential.new(owner: @target, api_connector: connector, provider: OauthCredential::CONNECTOR_PROVIDER,
                               grant_type: "authorization_code", resource: "https://api.example.com", status: :active, expires_at: 1.hour.from_now)
    cred.access_token = "at-0"
    cred.refresh_token = "rt-0"
    cred.save!
  end

  test "an install of a canvas template lists reviewers and connections" do
    items = @install.setup_items.order(:position)

    assert_equal [ "reviewers:#{@review.id}", "connect:#{@installed_connector.id}" ], items.where(kind: %w[reviewers connect]).pluck(:ref)
    assert_equal({ "step_id" => @review.id, "workflow_id" => @workflow.id, "step_name" => "Review", "label" => "Account manager", "required" => true },
                 item("reviewers").detail)
    assert_operator item("reviewers").position, :>, items.where.not(kind: %w[reviewers connect]).maximum(:position)
  end

  test "a connector no step of the installed workflow calls gets no connect item" do
    idle = create(:api_connector, scope: @scenario.project, name: "Google Drive")
    make_canvas_connector_oauth(idle, name: "Google Drive")
    other = create(:project, company: @company, owner: @user)
    install = install_canvas_template!(@scenario, target: other, key: "k2", slug: "monthly-kpis-2", api_connector_ids: [ idle.id ]).install

    assert_equal [ "Google Analytics 4" ], install.setup_items.where(kind: "connect").map { |entry| entry.detail["name"] }
    assert ApiConnector.for_project(other).exists?(name: "Google Drive")
  end

  test "activation waits for reviewers and connections" do
    trigger = item("trigger")
    error = assert_raises(Templates::SetupChecklist::Error) { checklist.activate_trigger!(trigger) }
    assert_equal "Before turning this on: Choose reviewers for Review (Account manager); Connect Google Analytics 4.", error.message
    assert_equal false, TriggerBinding.find(trigger.detail["trigger_id"]).enabled # rubocop:disable Minitest/RefuteFalse

    checklist.set_reviewers!(item("reviewers"), [ { "type" => "user", "id" => @member.id } ])
    connect!(@installed_connector)
    checklist.refresh!.activate_trigger!(trigger.reload)

    assert TriggerBinding.find(trigger.detail["trigger_id"]).enabled
  end

  test "a connection made elsewhere and reviewers chosen on the canvas resolve their items on refresh" do
    @review.update!(kind_config: @review.kind_config.merge("reviewers" => [ { "type" => "user", "id" => @member.id } ]))
    connect!(@installed_connector)

    checklist.refresh!

    assert_equal [ "done", "done" ], [ item("reviewers").status, item("connect").status ]
  end

  test "activation reads the connection and reviewers as they are now, not as the page last showed them" do
    @review.update!(kind_config: @review.kind_config.merge("reviewers" => [ { "type" => "user", "id" => @member.id } ]))
    connect!(@installed_connector)

    checklist.activate_trigger!(item("trigger"))

    assert TriggerBinding.find(item("trigger").detail["trigger_id"]).enabled
  end

  test "a connection and a required reviewers item can't be dismissed, and the schedule stays off" do
    [ item("reviewers"), item("connect") ].each do |blocking|
      error = assert_raises(Templates::SetupChecklist::Error) { checklist.dismiss!(blocking) }
      assert_equal "This can't be skipped: the trigger stays off until it is done", error.message
      assert_equal "pending", blocking.reload.status
    end

    assert_raises(Templates::SetupChecklist::Error) { checklist.activate_trigger!(item("trigger")) }
  end

  test "a reviewers item that is not required can be dismissed" do
    optional = item("reviewers")
    optional.update!(detail: optional.detail.merge("required" => false))

    checklist.dismiss!(optional)

    assert_equal "dismissed", optional.reload.status
  end

  test "an item whose approval step was deleted or whose connector was archived resolves and stops blocking" do
    @review.update_columns(deleted_at: Time.current)
    @installed_connector.update!(archived_at: Time.current)

    checklist.refresh!.activate_trigger!(item("trigger"))

    assert_equal [ "dismissed", "dismissed" ], [ item("reviewers").status, item("connect").status ]
    assert_equal "No longer in this project", item("connect").detail["reason"]
    assert TriggerBinding.find(item("trigger").detail["trigger_id"]).enabled
  end

  test "reviewers are not saved on a deleted step" do
    @review.update_columns(deleted_at: Time.current)

    assert_raises(ActiveRecord::RecordNotFound) { checklist.set_reviewers!(item("reviewers"), [ { "type" => "user", "id" => @member.id } ]) }
  end

  test "a column trigger of the install waits on the same items" do
    column = create(:board_column, board: create(:board, project: @target))
    binding = ColumnWorkflowBinding.create!(board_column: column, workflow: @workflow, trigger_mode: :manual)
    @install.setup_items.create!(kind: "trigger", ref: "trigger:column", detail: { "record" => "column", "trigger_id" => binding.id, "activate_mode" => "auto" })

    assert_raises(ActiveRecord::RecordInvalid) { binding.update!(trigger_mode: :auto) }
    assert_match(/Before turning this on: Choose reviewers for Review/, binding.errors.full_messages.to_sentence)
    assert_predicate ColumnWorkflowBinding.create!(board_column: create(:board_column, board: column.board), workflow: @workflow, trigger_mode: :auto), :persisted?
  end

  test "reviewers the project can't use are refused with the model's message" do
    error = assert_raises(Templates::SetupChecklist::Error) { checklist.set_reviewers!(item("reviewers"), [ { "type" => "user", "id" => @outsider.id } ]) }

    assert_match(/can't decide in this project/, error.message)
    assert_equal "pending", item("reviewers").status
    assert_nil @review.reload.kind_config["reviewers"]
  end

  test "an empty choice is refused" do
    error = assert_raises(Templates::SetupChecklist::Error) { checklist.set_reviewers!(item("reviewers"), []) }

    assert_equal "Choose at least one person or team", error.message
  end

  test "saved reviewers land on the step as a new version of the workflow" do
    assert_difference -> { @workflow.entity_versions.count }, 1 do
      checklist.set_reviewers!(item("reviewers"), [ { "type" => "user", "id" => @member.id } ])
    end

    assert_equal [ { "type" => "user", "id" => @member.id } ], @review.reload.kind_config["reviewers"]
    assert_equal "done", item("reviewers").status
    assert_equal false, @review.kind_config["notify"] # rubocop:disable Minitest/RefuteFalse
  end

  test "a reviewers item of a step outside this project is not reachable through a forged detail" do
    other = @scenario.project.workflows.sole.steps.not_deleted.find_by!(kind: "approval")
    before = other.kind_config
    forged = @install.setup_items.create!(kind: "reviewers", ref: "reviewers:forged",
                                          detail: { "step_id" => other.id, "workflow_id" => other.workflow_id, "step_name" => "x", "label" => "x", "required" => true })

    assert_raises(ActiveRecord::RecordNotFound) { checklist.set_reviewers!(forged, [ { "type" => "user", "id" => @member.id } ]) }
    assert_equal before, other.reload.kind_config
  end
end
