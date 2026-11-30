# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::Workflows::TriggerOutputsTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    @workflow = create(:workflow, scope: @project)
    sign_in_as(@owner)
  end

  test "lists the outputs of the workflow's triggers" do
    create(:trigger_binding, project: @project, workflow: @workflow, created_by: @owner,
                             event_type: "schedule.fired", schedule_config: { "cron" => "0 9 * * 1" })

    get outputs_api_v1_project_workflow_triggers_path(@project, @workflow)

    assert_response :success
    outputs = response.parsed_body["outputs"].index_by { |output| output["key"] }

    assert_equal({ "key" => "period.week_start", "type" => "aixle/date@1", "label" => "Start of this week (Monday)",
                   "triggers" => %w[manual schedule] }, outputs["period.week_start"])
    assert_equal "aixle/datetime@1", outputs["fired_at"]["type"]
  end

  test "a workflow without triggers has no outputs" do
    get outputs_api_v1_project_workflow_triggers_path(@project, @workflow)

    assert_response :success
    assert_empty response.parsed_body["outputs"]
  end

  test "another project's workflow is not found" do
    other = create(:workflow, scope: create(:project, company: @company, owner: @owner))

    get outputs_api_v1_project_workflow_triggers_path(@project, other)

    assert_response :not_found
  end

  test "a draft lists the outputs of its live workflow's triggers" do
    create(:trigger_binding, project: @project, workflow: @workflow, created_by: @owner,
                             event_type: "schedule.fired", schedule_config: { "cron" => "0 9 * * 1" })
    draft = WorkflowDrafts.open!(@workflow, actor: Versions::Actor.ui(@owner))

    get outputs_api_v1_project_workflow_triggers_path(@project, draft)

    assert_response :success
    assert_includes response.parsed_body["outputs"].pluck("key"), "period.week_start"
  end

  test "a disabled trigger provides only the values a manual run gets" do
    create(:trigger_binding, project: @project, workflow: @workflow, created_by: @owner, enabled: false,
                             event_type: "schedule.fired", schedule_config: { "cron" => "0 9 * * 1" })

    get outputs_api_v1_project_workflow_triggers_path(@project, @workflow)

    outputs = response.parsed_body["outputs"]
    assert_includes outputs.pluck("key"), "period.week_start"
    assert_equal [ [ "manual" ] ], outputs.pluck("triggers").uniq
  end
end
