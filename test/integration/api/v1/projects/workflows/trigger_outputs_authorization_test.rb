# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::Workflows::TriggerOutputsAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    @workflow = create(:workflow, scope: @project)
  end

  teardown { teardown_authz }

  test "outputs is a project read" do
    assert_project_read(transport: :api) { get outputs_api_v1_project_workflow_triggers_path(@project, @workflow) }
  end
end
