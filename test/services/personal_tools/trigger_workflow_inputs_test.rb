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

  test "MCP passes a record input as an object or as JSON text" do
    @workflow.update!(config: { "inputs" => INPUTS + [ { "name" => "customer", "label" => "Customer", "type" => "aixle/record@1", "required" => false } ] })

    as_object = call(inputs: { "since" => "2026-11-01", "customer" => { "name" => "Acme" } })
    as_text = call(inputs: { "since" => "2026-11-01", "customer" => '{"name": "Acme"}' })
    refused = call(inputs: { "since" => "2026-11-01", "customer" => "[1]" })

    [ as_object, as_text ].each do |started|
      assert_equal({ "name" => "Acme" }, WorkflowRun.find(JSON.parse(started[:stdout])["run_id"]).shared_context.dig("input", "customer"))
    end
    assert_equal 1, refused[:exit_code]
    assert_match(/Customer: must be a JSON object/, refused[:stderr])
  end

  test "the tool advertises an inputs object" do
    assert_equal "object", PersonalTools::TriggerWorkflow.tool_definition.input_schema.dig("properties", "inputs", "type")
  end

  test "inputs that are not an object are a clean error" do
    result = call(inputs: [ 1, 2 ])

    assert_equal 1, result[:exit_code]
    assert_match(/inputs must be an object/, result[:stderr])
  end

  test "unknown keys are reported once each, capped" do
    result = call(inputs: { "since" => "2026-11-01" }.merge((1..40).to_h { |i| [ "k#{i}", "x" ] }))

    assert_equal 1, result[:exit_code]
    assert_operator result[:stderr].scan("is not an input").size, :<=, 10
  end
end
