# frozen_string_literal: true

require "test_helper"

class WorkflowServiceRetryInputsTest < ActiveSupport::TestCase
  INPUTS = [ { "name" => "region", "label" => "Region", "type" => "aixle/string@1", "required" => false, "default" => "EU" },
             { "name" => "since", "label" => "Since", "type" => "aixle/date@1", "required" => true } ].freeze

  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company)
    create(:agent_credential, user: @user, company: @company)
    @workflow = create(:workflow, scope: @project, config: { "inputs" => INPUTS })
    create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    TemporalService.stubs(:workflow_open?).returns(false)
    @run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web,
                                 inputs: { "region" => "US", "since" => "2026-11-01" })
    @run.update_columns(state: "failed")
    @step_run = @run.step_runs.first
    @step_run.update_columns(state: "failed")
  end

  def retry_it = WorkflowService.retry_step(step_run: @step_run, confirm_resend: true)

  test "a retry keeps the typed values, including a required one without a default" do
    result = retry_it

    assert result[:ok], result[:error]
    assert_equal({ "region" => "US", "since" => "2026-11-01" }, result[:run].shared_context["input"])
    assert_nil result[:run].failure_reason
  end

  test "a retry after the declaration changed so a value no longer validates is refused" do
    @workflow.update!(config: { "inputs" => [ INPUTS.first.except("default").merge("type" => "aixle/integer@1"), INPUTS.last ] })

    assert_no_difference "WorkflowRun.count" do
      result = retry_it

      assert_not result[:ok]
      assert_equal "Region: must be a whole number", result[:error]
    end
  end

  test "a retry keeps a record value as an object and refuses it when the type changed" do
    record = { "name" => "customer", "label" => "Customer", "type" => "aixle/record@1", "required" => false }
    @workflow.update!(config: { "inputs" => INPUTS + [ record ] })
    run = WorkflowService.start(workflow: @workflow, project: @project, user: @user, source: :web,
                                inputs: { "since" => "2026-11-01", "customer" => '{"name": "Acme"}' })
    run.update_columns(state: "failed")
    run.step_runs.first.update_columns(state: "failed")

    kept = WorkflowService.retry_step(step_run: run.step_runs.first, confirm_resend: true)
    assert kept[:ok], kept[:error]
    assert_equal({ "name" => "Acme" }, kept[:run].shared_context.dig("input", "customer"))
    assert_equal WorkflowService::RETRY_STILL_OPEN, WorkflowService.retry_step(step_run: run.step_runs.first, confirm_resend: true)[:error]
    kept[:run].update_columns(state: "failed")

    @workflow.update!(config: { "inputs" => INPUTS + [ record.merge("type" => "aixle/integer@1") ] })
    assert_equal "Customer: must be a whole number", WorkflowService.retry_step(step_run: run.step_runs.first, confirm_resend: true)[:error]
  end

  test "a retry after a required input was added is refused" do
    @workflow.update!(config: { "inputs" => INPUTS + [ { "name" => "extra", "label" => "Extra", "type" => "aixle/string@1", "required" => true } ] })

    assert_no_difference "WorkflowRun.count" do
      assert_equal "Extra: is required. Start a new run from the form instead.", retry_it[:error]
    end
  end

  test "a retry after the inputs were removed carries none" do
    @workflow.update!(config: {})

    assert_not retry_it[:run].shared_context.key?("input")
  end

  test "a retry after one of two inputs was removed drops its stored value" do
    @workflow.update!(config: { "inputs" => [ INPUTS.last ] })
    result = retry_it

    assert result[:ok], result[:error]
    assert_equal({ "since" => "2026-11-01" }, result[:run].shared_context["input"])
  end

  test "a retry after a rename drops the old name and takes the new one's default" do
    renamed = { "name" => "area", "label" => "Area", "type" => "aixle/string@1", "required" => true, "default" => "EU" }
    @workflow.update!(config: { "inputs" => [ renamed, INPUTS.last ] })
    result = retry_it

    assert result[:ok], result[:error]
    assert_equal({ "area" => "EU", "since" => "2026-11-01" }, result[:run].shared_context["input"])
  end

  test "a retry after a rename to a required name without a default says to start a new run" do
    @workflow.update!(config: { "inputs" => [ { "name" => "area", "label" => "Area", "type" => "aixle/string@1", "required" => true }, INPUTS.last ] })

    assert_no_difference "WorkflowRun.count" do
      assert_equal "Area: is required. Start a new run from the form instead.", retry_it[:error]
    end
  end
end
