# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::WorkflowRunsInputsTest < ActionDispatch::IntegrationTest
  INPUTS = [ { "name" => "region", "label" => "Region", "type" => "aixle/string@1", "required" => true, "default" => "EU" },
             { "name" => "since", "label" => "Since", "type" => "aixle/date@1", "required" => true } ].freeze

  setup do
    @company = create(:company)
    @admin = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @admin)
    create(:agent_credential, user: @admin, company: @company)
    @workflow = create(:workflow, scope: @project, config: { "inputs" => INPUTS })
    create(:step, workflow: @workflow, position: 1)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    sign_in_as(@admin)
  end

  test "posted inputs reach the run" do
    post company_project_workflow_runs_path(@project),
         params: { workflow_run: { workflow_id: @workflow.id, inputs: { region: "US", since: "2026-11-01" } } }

    run = WorkflowRun.order(:id).last
    assert_redirected_to company_project_workflow_run_path(@project, run)
    assert_equal({ "region" => "US", "since" => "2026-11-01" }, run.shared_context["input"])
  end

  test "an invalid value comes back as an error" do
    assert_no_difference "WorkflowRun.count" do
      post company_project_workflow_runs_path(@project),
           params: { workflow_run: { workflow_id: @workflow.id, inputs: { region: "US", since: "soon" } } }
    end

    assert_response :redirect
    assert_equal "Since: must be a date like 2026-11-28", flash[:alert]
    assert_equal [ "Since: must be a date like 2026-11-28" ], Array(session[:inertia_errors].with_indifferent_access[:inputs])
  end

  test "a record typed as JSON text or sent as an object reaches the run as an object" do
    @workflow.update!(config: { "inputs" => INPUTS + [ { "name" => "customer", "label" => "Customer", "type" => "aixle/record@1", "required" => false } ] })

    post company_project_workflow_runs_path(@project),
         params: { workflow_run: { workflow_id: @workflow.id, inputs: { since: "2026-11-01", customer: '{"name": "Acme"}' } } }
    assert_equal({ "name" => "Acme" }, WorkflowRun.order(:id).last.shared_context.dig("input", "customer"))

    post company_project_workflow_runs_path(@project),
         params: { workflow_run: { workflow_id: @workflow.id, inputs: { since: "2026-11-01", customer: { name: "Beta" } } } }
    assert_equal({ "name" => "Beta" }, WorkflowRun.order(:id).last.shared_context.dig("input", "customer"))

    assert_no_difference "WorkflowRun.count" do
      post company_project_workflow_runs_path(@project),
           params: { workflow_run: { workflow_id: @workflow.id, inputs: { since: "2026-11-01", customer: "[1]" } } }
    end
    assert_equal "Customer: must be a JSON object", flash[:alert]
  end

  test "an optional record sent as an array or a number is refused, not dropped" do
    @workflow.update!(config: { "inputs" => INPUTS + [ { "name" => "customer", "label" => "Customer", "type" => "aixle/record@1", "required" => false } ] })

    [ [ 1, 2 ], 5 ].each do |value|
      assert_no_difference "WorkflowRun.count" do
        post company_project_workflow_runs_path(@project), as: :json,
             params: { workflow_run: { workflow_id: @workflow.id, inputs: { since: "2026-11-01", customer: value } } }
      end
      assert_equal "Customer: must be a JSON object", flash[:alert], value.inspect
    end
  end

  test "a record default the form pretty-prints starts a run when sent back unchanged" do
    object = { "rows" => Array.new(40) { |i| { "id" => i, "name" => "n" * 60 } } }
    @workflow.update!(config: { "inputs" => INPUTS + [ { "name" => "customer", "label" => "Customer", "type" => "aixle/record@1", "required" => false, "default" => object } ] })

    post company_project_workflow_runs_path(@project),
         params: { workflow_run: { workflow_id: @workflow.id, inputs: { since: "2026-11-01", customer: JSON.pretty_generate(object) } } }

    assert_equal object, WorkflowRun.order(:id).last.shared_context.dig("input", "customer")
  end

  test "an undeclared name is not permitted through" do
    post company_project_workflow_runs_path(@project),
         params: { workflow_run: { workflow_id: @workflow.id, inputs: { since: "2026-11-01", sneaky: "1" } } }

    assert_equal({ "region" => "EU", "since" => "2026-11-01" }, WorkflowRun.order(:id).last.shared_context["input"])
  end

  test "a start without the inputs key is refused with a field error" do
    assert_no_difference "WorkflowRun.count" do
      post company_project_workflow_runs_path(@project), params: { workflow_run: { workflow_id: @workflow.id } }
    end

    assert_response :redirect
    assert_equal "Since: is required", flash[:alert]
    assert_equal [ "Since: is required" ], Array(session[:inertia_errors].with_indifferent_access[:inputs])
  end

  test "retrying a failed run keeps the typed values" do
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @admin, source: :web, inputs: { "region" => "US", "since" => "2026-11-01" })
    run.update_columns(state: "failed")
    TemporalService.stubs(:workflow_open?).returns(false)
    step_run = run.step_runs.first
    step_run.update_columns(state: "failed")

    post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: step_run.id, confirm_resend: "1" }

    assert_equal({ "region" => "US", "since" => "2026-11-01" }, WorkflowRun.order(:id).last.shared_context["input"])
  end

  test "the page of a run started from the form loads a plain step without its sub-steps" do
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @admin, source: :web, inputs: { "region" => "US", "since" => "2026-11-01" })

    get company_project_workflow_run_path(@project, run)

    assert_response :success
  end
end
