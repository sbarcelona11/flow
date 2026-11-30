# frozen_string_literal: true

require "test_helper"

# A trigger a template installed stays off until the install's reviewers and connections are done, on every way of
# switching it on: the checklist (setup_checklist_test), the workflow page and API, and the MCP tool.
class TemplateInstallTriggerGateTest < ActionDispatch::IntegrationTest
  include CanvasTemplateHelper
  include PackageHelper

  setup do
    @scenario = WorkflowCanvasScenario.new.build
    @admin = @scenario.user
    canvas = build_canvas_workflow(@scenario)
    make_canvas_connector_oauth(canvas.connector)
    @project = create(:project, company: @scenario.company, owner: @admin)
    resolve_hosts_publicly!
    @install = install_canvas_template!(@scenario, target: @project, reviewer_labels: { canvas.review.id => "Account manager" }).install
    @workflow = @project.workflows.sole
    @workflow.steps.each { |step| step.update!(allow_non_interactive: true) }
    @review = @workflow.steps.not_deleted.find_by!(kind: "approval")
    @binding = TriggerBinding.find(@install.setup_items.find_by!(kind: "trigger").detail["trigger_id"])
    @message = "Before turning this on: Choose reviewers for Review (Account manager); Connect Google Analytics 4."
    sign_in_as(@admin)
  end

  def finish_setup!
    member = create(:user, :employee, :onboarding_completed, company: @scenario.company)
    @project.add_collaborator(member)
    @review.update!(kind_config: @review.kind_config.merge("reviewers" => [ { "type" => "user", "id" => member.id } ]))
    connector = ApiConnector.for_project(@project).find_by!(name: "Google Analytics 4")
    cred = OauthCredential.new(owner: @project, api_connector: connector, provider: OauthCredential::CONNECTOR_PROVIDER,
                               grant_type: "authorization_code", resource: "https://api.example.com", status: :active, expires_at: 1.hour.from_now)
    cred.access_token = "at-0"
    cred.refresh_token = "rt-0"
    cred.save!
  end

  def api_enable(binding) = patch(api_v1_project_workflow_trigger_path(@project, @workflow, binding), as: :json, params: { trigger: { enabled: true } })

  def call_tool(name, args)
    post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: name, arguments: args } }.to_json,
                 headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                            "Authorization" => "Bearer #{@admin.regenerate_mcp_token!}" }
    response.parsed_body
  end

  def mcp_enable(binding)
    call_tool("update_workflow_trigger", { project_id: @project.id, workflow_id: @workflow.id, trigger_id: binding.id, kind: "schedule", enabled: true })
  end

  def other_trigger!
    create(:trigger_binding, project: @project, workflow: @workflow, created_by: @admin, event_type: "schedule.fired",
                             schedule_config: { "cron" => "0 9 * * 1" }, enabled: false)
  end

  test "the workflow page and API refuse to enable it until the setup is done" do
    api_enable(@binding)

    assert_response :unprocessable_content
    assert_includes response.parsed_body["errors"].join, @message
    assert_equal false, @binding.reload.enabled # rubocop:disable Minitest/RefuteFalse

    finish_setup!
    api_enable(@binding)

    assert_response :success, response.body
    assert @binding.reload.enabled
  end

  test "the MCP tool refuses to enable it until the setup is done" do
    body = mcp_enable(@binding)

    assert body.dig("result", "isError")
    assert_includes body.dig("result", "content").map { |c| c["text"] }.join(" "), @message
    assert_equal false, @binding.reload.enabled # rubocop:disable Minitest/RefuteFalse

    finish_setup!
    refute mcp_enable(@binding).dig("result", "isError")
    assert @binding.reload.enabled
  end

  test "a trigger no template installed is unaffected on both paths" do
    api_trigger = other_trigger!
    mcp_trigger = other_trigger!

    api_enable(api_trigger)
    assert_response :success, response.body
    refute mcp_enable(mcp_trigger).dig("result", "isError")

    assert_equal [ true, true ], [ api_trigger.reload.enabled, mcp_trigger.reload.enabled ]
  end
end
