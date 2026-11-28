# frozen_string_literal: true

require "test_helper"

class PersonalTools::TriggerWorkflowInputsTest < ActiveSupport::TestCase
  INPUTS = [ { "name" => "since", "label" => "Since", "type" => "aixle/date@1", "required" => true } ].freeze

  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company)
    create(:agent_credential, user: @user, company: @company)
    @workflow = create(:workflow, scope: @project, config: { "inputs" => INPUTS })
    create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
  end

  def call(**args)
    PersonalTools::TriggerWorkflow.new(params: { project_id: @project.id, workflow_id: @workflow.id }.merge(args), user: @user).execute
  end

  test "MCP passes inputs and is refused without a required one" do
    refused = call

    assert_equal 1, refused[:exit_code]
    assert_match(/Since: is required/, refused[:stderr])

    started = call(inputs: { "since" => "2026-11-01" })
    assert_equal({ "since" => "2026-11-01" }, WorkflowRun.find(JSON.parse(started[:stdout])["run_id"]).shared_context["input"])
  end

  test "the tool advertises an inputs object" do
    assert_equal "object", PersonalTools::TriggerWorkflow.tool_definition.input_schema.dig("properties", "inputs", "type")
  end
end
