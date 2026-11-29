# frozen_string_literal: true

require "test_helper"

# A webhook condition names a field of the sender's payload, which the ingress keeps in its own casing,
# so the stored condition must keep that casing too.
class Api::V1::Projects::Workflows::TriggersFilterPredicateTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    @workflow = create(:workflow, scope: @project)
    sign_in_as(@owner)
  end

  test "a webhook condition on a camelCase field is stored with its casing and matches a payload with that casing" do
    post api_v1_project_workflow_triggers_path(@project, @workflow), as: :json, params: {
      trigger: { kind: "webhook", name: "Paid", trigger_mode: "auto", filter_predicate: { eventType: "paid", Status: { op: "eq", value: "OK" } } }
    }

    assert_response :created, response.body
    binding = TriggerBinding.order(:id).last
    assert_equal %w[Status eventType], binding.filter_predicate.keys.sort
    assert binding.matches?({ "eventType" => "paid", "Status" => "OK" })
    assert_not binding.matches?({ "event_type" => "paid", "status" => "OK" })
  end

  test "editing a webhook condition keeps the casing too" do
    post api_v1_project_workflow_triggers_path(@project, @workflow), as: :json,
         params: { trigger: { kind: "webhook", name: "Paid", trigger_mode: "auto", filter_predicate: {} } }
    binding = TriggerBinding.order(:id).last

    patch api_v1_project_workflow_trigger_path(@project, @workflow, binding), as: :json,
          params: { trigger: { filter_predicate: { orderStatus: "shipped" } } }

    assert_response :success, response.body
    assert_equal({ "orderStatus" => "shipped" }, binding.reload.filter_predicate)
  end
end
