# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::WorkflowRunsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @credential = create(:agent_credential, user: @user, company: @company)
    sign_in_as(@user)
  end

  teardown { Bullet.enable = true }

  test "index redirects into the unified sessions and runs list" do
    create_list(:workflow_run, 2, workflow: @workflow, project: @project, user: @user)

    get company_project_workflow_runs_path(@project)
    assert_redirected_to company_project_sessions_path(@project, type: "run")
  end

  test "show hands the run page each file's provenance" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)
    create(:workflow_run_asset, workflow_run: run, name: "image.png", content_type: "image/png",
                                provenance: { "generated_by" => "gemini/generate_image", "model" => "gemini-x",
                                              "ai_generated" => true })
    create(:workflow_run_asset, workflow_run: run, name: "notes.md")

    get company_project_workflow_run_path(@project, run)

    assert_inertia_props do |props|
      assets = props[:assets].index_by { |a| a[:name] }
      assets["image.png"][:provenance] ==
        { "generatedBy" => "gemini/generate_image", "model" => "gemini-x", "aiGenerated" => true } &&
        assets["notes.md"][:provenance].nil?
    end
  end

  test "show renders workflow run page" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)

    get company_project_workflow_run_path(@project, run)
    assert_inertia_page "Projects/WorkflowRuns/ShowPage"
  end

  test "status tells whether the run has ended" do
    running = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    completed = create(:workflow_run, :completed, workflow: @workflow, project: @project, user: @user)

    get status_company_project_workflow_run_path(@project, running)
    assert_response :success
    assert_equal({ "id" => running.id, "state" => "running", "finished" => false }, response.parsed_body)

    get status_company_project_workflow_run_path(@project, completed)
    assert_equal({ "id" => completed.id, "state" => "completed", "finished" => true }, response.parsed_body)
  end

  test "status does not answer for a run of another project" do
    other_project = create(:project, company: @company, owner: @user)
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)

    get status_company_project_workflow_run_path(other_project, run)
    assert_response :not_found
  end

  test "create redirects on success" do
    create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
    mock_workflow_execution_start

    post company_project_workflow_runs_path(@project), params: {
      workflow_run: { workflow_id: @workflow.id, mode: "non_interactive" }
    }
    assert_redirected_to company_project_workflow_run_path(@project, WorkflowRun.sole)
    assert_equal "web", WorkflowRun.sole.source
  end

  test "an impersonated session cannot start a workflow whose actions create public file links" do
    create(:step, workflow: @workflow, position: 1).update_columns(
      kind: "action", kind_config: { "target" => "rest_operation", "api_operation_id" => 1, "effect" => "read",
                                     "arguments" => { "u" => { "$link" => "{{asset:1}}" } } }
    )
    UserSession.where(user: @user).update_all(impersonator_id: create(:user, :admin, company: @company).id)

    assert_no_difference("WorkflowRun.count") do
      post company_project_workflow_runs_path(@project), params: { workflow_run: { workflow_id: @workflow.id, mode: "non_interactive" } }
    end

    assert_match(/own session, not an impersonated one/, flash[:alert])
  end

  test "cancel redirects" do
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    WorkflowService.stubs(:cancel)

    post cancel_company_project_workflow_run_path(@project, run)
    assert_response :redirect
  end

  test "approve_step redirects" do
    step = create(:step, workflow: @workflow, position: 1)
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    create(:step_run, workflow_run: run, step: step, state: "running")
    WorkflowService.stubs(:approve_step)

    post approve_step_company_project_workflow_run_path(@project, run)
    assert_response :redirect
  end

  test "reject_step rejects the approval step and redirects to the run" do
    run, approval_run = parked_approval
    TemporalService.expects(:send_signal).with("workflow-execution-#{run.id}", "step_rejected", approval_run.id).once

    post reject_step_company_project_workflow_run_path(@project, run),
         params: { step_run_id: approval_run.id, note: "Wrong client" }

    assert_redirected_to company_project_workflow_run_path(@project, run)
    approval_run.reload
    assert_equal "failed", approval_run.state
    assert_equal "Rejected by #{@user.name}: Wrong client", approval_run.error_message
  end

  test "reject_step flashes an alert for an approval that was already resolved" do
    run, approval_run = parked_approval
    approval_run.mark_completed!

    post reject_step_company_project_workflow_run_path(@project, run), params: { step_run_id: approval_run.id }

    assert_redirected_to company_project_workflow_run_path(@project, run)
    assert_equal "This approval was already resolved.", flash[:alert]
    assert_equal "completed", approval_run.reload.state
  end

  test "approve_step on an approval step records the approver" do
    run, approval_run = parked_approval
    TemporalService.expects(:send_signal).with("workflow-execution-#{run.id}", "step_completed", approval_run.id).once

    post approve_step_company_project_workflow_run_path(@project, run),
         params: { step_run_id: approval_run.id, note: "Fine" }

    assert_redirected_to company_project_workflow_run_path(@project, run)
    assert_equal "Approved by #{@user.name}: Fine", approval_run.reload.step_note
  end

  test "approve_step on an agent step waiting for input approves it through WorkflowService" do
    step = create(:step, workflow: @workflow, position: 1)
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    waiting = create(:step_run, workflow_run: run, step: step, state: "waiting_input")
    WorkflowService.expects(:approve_step).with(step_run: waiting).once

    post approve_step_company_project_workflow_run_path(@project, run), params: { step_run_id: waiting.id }

    assert_redirected_to company_project_workflow_run_path(@project, run)
    assert_nil flash[:alert]
  end

  test "approve_step refuses a wait step" do
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    wait_step = create(:step, workflow: @workflow, position: 4, kind: "wait", kind_config: { "delay_seconds" => 60 })
    wait_run = create(:step_run, workflow_run: run, step: wait_step, state: "running")
    TemporalService.expects(:send_signal).never

    post approve_step_company_project_workflow_run_path(@project, run), params: { step_run_id: wait_run.id }

    assert_redirected_to company_project_workflow_run_path(@project, run)
    assert_equal "Wait steps continue on their own; skip the step to stop waiting.", flash[:alert]
    assert_equal "running", wait_run.reload.state
  end

  test "a viewer cannot reject" do
    run, approval_run = parked_approval
    viewer = create(:user, :viewer, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(viewer)

    post reject_step_company_project_workflow_run_path(@project, run), params: { step_run_id: approval_run.id }

    assert_equal "waiting_input", approval_run.reload.state
  end

  test "retry_step redirects" do
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    WorkflowService.stubs(:retry_step).returns(ok: true)

    post retry_step_company_project_workflow_run_path(@project, run)
    assert_response :redirect
  end

  test "retry_step flashes an alert when WorkflowService reports failure" do
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, :failed, workflow_run: run)
    WorkflowService.stubs(:retry_step).returns(ok: false, error: "Something went wrong.")

    post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: step_run.id }

    assert_response :redirect
    follow_redirect!
    assert_equal "Something went wrong.", flash[:alert]
  end

  test "retry_step on a failed run starts a new run and redirects to it" do
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, :failed, workflow_run: run)
    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

    assert_difference("WorkflowRun.count", 1) do
      post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: step_run.id }
    end

    new_run = WorkflowRun.order(:created_at).last
    assert_redirected_to company_project_workflow_run_path(@project, new_run)
    assert_not_equal run.id, new_run.id

    follow_redirect!
    assert_nil flash[:alert]
    # The old run is untouched.
    assert_equal "failed", run.reload.state
  end

  test "retry_step on a failed run whose retry was cancelled retries that retry" do
    run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
    step_run = create(:step_run, :failed, workflow_run: run)
    cancelled = create(:workflow_run, :cancelled, workflow: @workflow, project: @project, user: @user, retried_from_run: run)
    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

    assert_difference("WorkflowRun.count", 1) do
      post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: step_run.id }
    end

    new_run = WorkflowRun.order(:created_at).last
    assert_equal cancelled, new_run.retried_from_run
    assert_redirected_to company_project_workflow_run_path(@project, new_run)
    follow_redirect!
    assert_nil flash[:alert]
  end

  test "approve_step targets the given step_run_id when a run has more than one active step" do
    step_a = create(:step, workflow: @workflow, position: 1)
    step_b = create(:step, workflow: @workflow, position: 2)
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    create(:step_run, workflow_run: run, step: step_a, state: "running")
    second_step_run = create(:step_run, workflow_run: run, step: step_b, state: "waiting_input")

    WorkflowService.expects(:approve_step).with(step_run: second_step_run)

    post approve_step_company_project_workflow_run_path(@project, run), params: { step_run_id: second_step_run.id }
    assert_response :redirect
  end

  test "skip_step targets the given step_run_id when a run has more than one active step" do
    step_a = create(:step, workflow: @workflow, position: 1)
    step_b = create(:step, workflow: @workflow, position: 2)
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    create(:step_run, workflow_run: run, step: step_a, state: "running")
    second_step_run = create(:step_run, workflow_run: run, step: step_b, state: "waiting_input")

    WorkflowService.expects(:skip_step).with(step_run: second_step_run, user: @user, reason: "not needed")

    post skip_step_company_project_workflow_run_path(@project, run),
         params: { step_run_id: second_step_run.id, reason: "not needed" }
    assert_response :redirect
  end

  test "retry_step 404s when step_run_id belongs to a different run" do
    other_run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)
    foreign_step_run = create(:step_run, :failed, workflow_run: other_run)
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)

    post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: foreign_step_run.id }
    assert_response :not_found
  end

  test "skip_step redirects" do
    step = create(:step, workflow: @workflow, position: 1)
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    create(:step_run, workflow_run: run, step: step, state: "running")
    WorkflowService.stubs(:skip_step)

    post skip_step_company_project_workflow_run_path(@project, run), params: { reason: "skip" }
    assert_response :redirect
  end

  test "viewer collaborator can read index but cannot create a run" do
    viewer = create(:user, :viewer, :onboarding_completed, company: @company,
                                    email: "client@ext.com", password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(viewer)
    sign_in_as(viewer)

    get company_project_workflow_runs_path(@project)
    assert_redirected_to company_project_sessions_path(@project, type: "run")

    post company_project_workflow_runs_path(@project), params: {
      workflow_run: { workflow_id: @workflow.id, mode: "non_interactive" }
    }
    assert_response :redirect
    assert_equal 0, WorkflowRun.where(project: @project).count
  end

  test "create without any agent credential starts nothing and says to connect an agent" do
    @credential.destroy!
    create(:step, workflow: @workflow, position: 1)

    post company_project_workflow_runs_path(@project), params: { workflow_run: { workflow_id: @workflow.id } }

    assert_redirected_to company_project_workflow_runs_path(@project)
    assert_equal "No agent credentials. Connect an agent in Profile settings to run workflows.", flash[:alert]
    assert_equal 0, WorkflowRun.count
  end

  test "create refuses a Custom run that switches on auto-run for a step requiring input" do
    step = create(:step, workflow: @workflow, position: 1, name: "Post to Slack", allow_non_interactive: false)

    post company_project_workflow_runs_path(@project), params: {
      workflow_run: { workflow_id: @workflow.id, mode: "mixed", step_overrides: { step.id.to_s => { "autoRun" => true } } }
    }, as: :json

    assert_redirected_to company_project_workflow_runs_path(@project)
    assert_equal "Cannot run automatically: steps Post to Slack require user interaction", flash[:alert]
    assert_equal 0, WorkflowRun.count
  end

  test "create normalizes camelCase step_overrides keys to snake_case" do
    create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
    mock_workflow_execution_start

    post company_project_workflow_runs_path(@project), params: {
      workflow_run: {
        workflow_id: @workflow.id,
        mode: "mixed",
        step_overrides: { "1" => { "autoRun" => true } }
      }
    }, as: :json

    assert_response :redirect
    assert_equal({ "1" => { "auto_run" => true } }, WorkflowRun.last.step_overrides)
  end

  test "create passes through already snake_case step_overrides keys unchanged" do
    create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
    mock_workflow_execution_start

    post company_project_workflow_runs_path(@project), params: {
      workflow_run: {
        workflow_id: @workflow.id,
        mode: "mixed",
        step_overrides: { "1" => { "auto_run" => true } }
      }
    }, as: :json

    assert_response :redirect
    assert_equal({ "1" => { "auto_run" => true } }, WorkflowRun.last.step_overrides)
  end

  test "create keeps only auto_run in a step override and drops unknown value fields (F16)" do
    create(:step, workflow: @workflow, position: 1, allow_non_interactive: true)
    mock_workflow_execution_start

    post company_project_workflow_runs_path(@project), params: {
      workflow_run: {
        workflow_id: @workflow.id,
        mode: "mixed",
        step_overrides: { "1" => { "auto_run" => true, "requested_model" => "sneaky", "evil" => { "x" => 1 } } }
      }
    }, as: :json

    assert_response :redirect
    assert_equal({ "1" => { "auto_run" => true } }, WorkflowRun.last.step_overrides)
  end

  test "approve_step and reject_step refuse an action step" do
    run, action_run = run_with_sent_action(state: :running)
    action_run.update!(state: "running")
    TemporalService.expects(:send_signal).never

    %i[approve_step reject_step].each do |action|
      post public_send("#{action}_company_project_workflow_run_path", @project, run), params: { step_run_id: action_run.id }

      assert_redirected_to company_project_workflow_run_path(@project, run)
      assert_equal "Action steps finish on their own; skip the step to stop waiting for it.", flash[:alert]
    end
    assert_equal "running", action_run.reload.state
  end

  test "retry_step refuses a run that already sent an action until the resend is confirmed" do
    run, action_run = run_with_sent_action(outcome: "unknown")
    TemporalService.stubs(:workflow_open?).returns(false)

    assert_no_difference("WorkflowRun.count") do
      post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: action_run.id }
    end

    assert_redirected_to company_project_workflow_run_path(@project, run)
    assert_equal "This retry would send these actions again: Billing Invoice · create_invoice. Check them, then confirm.",
                 flash[:alert]
  end

  test "retry_step with confirm_resend retries a run that already sent an action" do
    run, action_run = run_with_sent_action
    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

    assert_difference("WorkflowRun.count", 1) do
      post retry_step_company_project_workflow_run_path(@project, run),
           params: { step_run_id: action_run.id, confirm_resend: "true" }
    end

    assert_nil flash[:alert]
  end

  test "retry_step on an open run asks only about the actions of the step it retries" do
    run, action_run = run_with_sent_action(state: :running)
    _, other_run = run_with_sent_action(name: "Refund")
    other_run.update!(workflow_run: run)
    TemporalService.stubs(:workflow_open?).returns(true)
    TemporalService.expects(:send_signal).never

    post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: action_run.id }

    assert_equal "This retry would send these actions again: Billing Invoice · create_invoice. Check them, then confirm.",
                 flash[:alert]
  end

  test "retry_step on an open run asks about an earlier attempt of the same step" do
    run, first_attempt = run_with_sent_action(state: :running, outcome: "unknown")
    second_attempt = create(:step_run, :failed, workflow_run: run, step: first_attempt.step)
    ActionCall.create!(step_run: second_attempt, target_type: "mcp_tool", mcp_server: first_attempt.action_calls.first.mcp_server,
                       tool_name: "create_invoice", effect: "write", arguments: {}, attempted_at: Time.current)
              .finish!(outcome: "failed")
    TemporalService.stubs(:workflow_open?).returns(true)
    TemporalService.expects(:send_signal).never

    post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: second_attempt.id }

    assert_equal "This retry would send these actions again: Billing Invoice · create_invoice. Check them, then confirm.",
                 flash[:alert]
  end

  test "retry_step on an open run retries in place without asking when the retried step sent nothing" do
    run, = run_with_sent_action(state: :running)
    quiet_step = create(:step, workflow: @workflow, position: 50, name: "Quiet")
    quiet_run = create(:step_run, :failed, workflow_run: run, step: quiet_step)
    TemporalService.stubs(:workflow_open?).returns(true)
    TemporalService.expects(:send_signal).with(run.execution_workflow_id, "step_retried", anything).returns(ok: true)

    post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: quiet_run.id }

    assert_nil flash[:alert]
  end

  test "retry_step on a closed run asks about every action the new run would send again" do
    run, action_run = run_with_sent_action
    _, other_run = run_with_sent_action(name: "Refund")
    other_run.update!(workflow_run: run)
    TemporalService.stubs(:workflow_open?).returns(false)

    assert_no_difference("WorkflowRun.count") do
      post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: action_run.id }
    end

    assert_equal "This retry would send these actions again: Billing Invoice · create_invoice, Billing Refund · create_invoice. " \
                 "Check them, then confirm.", flash[:alert]
  end

  test "retry_step needs no confirmation for a read action or one that failed before sending" do
    %w[read].each do |effect|
      run, action_run = run_with_sent_action(effect: effect, name: "Lookup")
      TemporalService.stubs(:workflow_open?).returns(false)
      TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

      assert_difference("WorkflowRun.count", 1) do
        post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: action_run.id }
      end
    end
    run, action_run = run_with_sent_action(outcome: "failed", name: "Failed")

    assert_difference("WorkflowRun.count", 1) do
      post retry_step_company_project_workflow_run_path(@project, run), params: { step_run_id: action_run.id }
    end
  end

  test "edit_output saves the reviewer's text as a new output of the producing step" do
    producer = create(:step, workflow: @workflow, position: 1)
    approval = create(:step, workflow: @workflow, position: 2, kind: "approval",
                             depends_on_step_ids: [ producer.id ], kind_config: { "allow_edit" => true })
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    producer_run = create(:step_run, workflow_run: run, step: producer, state: "completed")
    approval_run = create(:step_run, workflow_run: run, step: approval, state: "waiting_input")
    asset = run.workflow_run_assets.create!(
      name: "draft.md", produced_by_step_run: producer_run, content_type: "text/markdown", file_size: 3,
      file: WorkflowRunAssetUploader.upload(StringIO.new("old"), :store)
    )

    assert_difference("WorkflowRunAsset.count", 1) do
      post edit_output_company_project_workflow_run_path(@project, run),
           params: { step_run_id: approval_run.id, asset_id: asset.id, content: "new" }
    end

    assert_redirected_to company_project_workflow_run_path(@project, run)
    assert_equal "new", WorkflowRunAsset.order(:id).last.file.read
  end

  test "edit_output flashes the refusal when the step does not allow editing" do
    producer = create(:step, workflow: @workflow, position: 1)
    approval = create(:step, workflow: @workflow, position: 2, kind: "approval", depends_on_step_ids: [ producer.id ])
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    producer_run = create(:step_run, workflow_run: run, step: producer, state: "completed")
    approval_run = create(:step_run, workflow_run: run, step: approval, state: "waiting_input")
    asset = create(:workflow_run_asset, workflow_run: run, produced_by_step_run: producer_run, name: "draft.md")

    assert_no_difference("WorkflowRunAsset.count") do
      post edit_output_company_project_workflow_run_path(@project, run),
           params: { step_run_id: approval_run.id, asset_id: asset.id, content: "new" }
    end

    assert_match(/does not allow editing/, flash[:alert])
  end

  test "revise_step asks the reviewed step for another version with the reviewer's instruction" do
    producer = create(:step, workflow: @workflow, position: 1)
    approval = create(:step, workflow: @workflow, position: 2, kind: "approval",
                             depends_on_step_ids: [ producer.id ], kind_config: { "max_revisions" => 1 })
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    approval_run = create(:step_run, workflow_run: run, step: approval, state: "waiting_input")
    TemporalService.expects(:send_signal).with(run.execution_workflow_id, "step_revised", approval_run.id).returns(ok: true)

    post revise_step_company_project_workflow_run_path(@project, run),
         params: { step_run_id: approval_run.id, instruction: "Shorter" }

    assert_redirected_to company_project_workflow_run_path(@project, run)
    assert_nil flash[:alert]
    assert_equal [ "revised", "Shorter" ], [ approval_run.reload.decision, approval_run.revision_instruction ]
  end

  test "revise_step carries the refusal to the page as an error and as a flash" do
    approval = create(:step, workflow: @workflow, position: 2, kind: "approval")
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    approval_run = create(:step_run, workflow_run: run, step: approval, state: "waiting_input")

    post revise_step_company_project_workflow_run_path(@project, run),
         params: { step_run_id: approval_run.id, instruction: "Shorter" }

    assert_match(/does not allow requesting another version/, flash[:alert])
    without_sub_steps_bullet { follow_redirect! }
    assert_inertia_props { |props| props[:errors][:reviseStep].to_s.include?("does not allow requesting another version") }
    assert_nil approval_run.reload.decision
  end

  test "revise_step on a step that is not an approval is refused" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    step_run = create(:step_run, workflow_run: run, step: create(:step, workflow: @workflow, position: 1), state: "waiting_input")

    post revise_step_company_project_workflow_run_path(@project, run),
         params: { step_run_id: step_run.id, instruction: "Shorter" }

    assert_equal "Only approval steps can ask for another version.", flash[:alert]
  end

  test "edit_output carries the refusal to the page as an error so the panel can show it inline" do
    producer = create(:step, workflow: @workflow, position: 1)
    approval = create(:step, workflow: @workflow, position: 2, kind: "approval", depends_on_step_ids: [ producer.id ])
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    producer_run = create(:step_run, workflow_run: run, step: producer, state: "completed")
    approval_run = create(:step_run, workflow_run: run, step: approval, state: "waiting_input")
    asset = create(:workflow_run_asset, workflow_run: run, produced_by_step_run: producer_run, name: "draft.md")

    post edit_output_company_project_workflow_run_path(@project, run),
         params: { step_run_id: approval_run.id, asset_id: asset.id, content: "new" }
    without_sub_steps_bullet { follow_redirect! }

    assert_inertia_props { |props| props[:errors][:editOutput].to_s.include?("does not allow editing") }
  end
  test "show hands the controller the newest text of each output a waiting allow_edit approval can edit" do
    run, approval_run, producer_run = editable_approval_run
    original = text_asset(run, producer_run, "draft.md", "old")
    edited = run.workflow_run_assets.create!(
      name: "draft.md", produced_by_step_run: producer_run, content_type: "text/markdown", file_size: 3,
      file: WorkflowRunAssetUploader.upload(StringIO.new("new"), :store),
      edited_by: @user, edited_at: Time.current, supersedes: original
    )
    text_asset(run, producer_run, "chart.png", "x", content_type: "image/png")

    get_run_page(run)

    assert_inertia_props do |props|
      rows = props[:editableAssets]
      rows.map { |r| r[:id] } == [ edited.id ] &&
        rows.first.values_at(:stepRunId, :name, :content, :editedBy) == [ approval_run.id, "draft.md", "new", @user.name ] &&
        rows.first[:originalUrl].present?
    end
  end

  test "show sends no asset text to a viewer who cannot decide the approval" do
    run, = editable_approval_run
    other = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(other)
    sign_in_as(other)

    get_run_page(run)

    assert_inertia_props { |props| props[:editableAssets] == [] }
  end

  test "show sends no asset text once the approval is decided" do
    run, approval_run, producer_run = editable_approval_run
    text_asset(run, producer_run, "draft.md", "old")
    approval_run.update!(state: "completed")

    get_run_page(run)

    assert_inertia_props { |props| props[:editableAssets] == [] }
  end

  test "show sends no asset text when the approval does not allow editing" do
    run, _approval_run, producer_run = editable_approval_run(allow_edit: false)
    text_asset(run, producer_run, "draft.md", "old")

    get_run_page(run)

    assert_inertia_props { |props| props[:editableAssets] == [] }
  end

  test "show leaves out a file that is not valid UTF-8 instead of failing the page" do
    run, approval_run, producer_run = editable_approval_run
    text_asset(run, producer_run, "bad.md", "caf\xE9".b)
    text_asset(run, producer_run, "good.md", "fine")

    get_run_page(run)

    assert_response :success
    assert_inertia_props { |props| props[:editableAssets].map { |r| [ r[:stepRunId], r[:name] ] } == [ [ approval_run.id, "good.md" ] ] }
  end

  test "show counts files it reads but discards against the budget" do
    run, _approval_run, producer_run = editable_approval_run
    Web::Company::Projects::WorkflowRunsController::MAX_EDITABLE_FILES_SENT.times { |i| text_asset(run, producer_run, "bad#{i}.md", "caf\xE9".b) }
    text_asset(run, producer_run, "late.md", "fine")

    get_run_page(run)

    assert_response :success
    assert_inertia_props { |props| props[:editableAssets] == [] }
  end

  test "show sends at most the file count it allows" do
    run, _approval_run, producer_run = editable_approval_run
    (Web::Company::Projects::WorkflowRunsController::MAX_EDITABLE_FILES_SENT + 1).times { |i| text_asset(run, producer_run, "f#{i}.md", "x") }

    get_run_page(run)

    assert_inertia_props { |props| props[:editableAssets].size == Web::Company::Projects::WorkflowRunsController::MAX_EDITABLE_FILES_SENT }
  end

  test "show sends at most the total text budget" do
    run, _approval_run, producer_run = editable_approval_run
    each = 190 * 1024
    ((Web::Company::Projects::WorkflowRunsController::MAX_EDITABLE_BYTES_SENT / each) + 1).times { |i| text_asset(run, producer_run, "f#{i}.md", "a" * each) }

    get_run_page(run)

    assert_inertia_props do |props|
      sent = props[:editableAssets].sum { |r| r[:content].bytesize }
      sent.positive? && sent <= Web::Company::Projects::WorkflowRunsController::MAX_EDITABLE_BYTES_SENT &&
        props[:editableAssets].size == Web::Company::Projects::WorkflowRunsController::MAX_EDITABLE_BYTES_SENT / each
    end
  end

  test "show is not hidden by a newer same-name file from a step the approval does not wait on" do
    run, _approval_run, producer_run = editable_approval_run
    mine = text_asset(run, producer_run, "draft.md", "mine")
    other = create(:step, workflow: @workflow, position: 9)
    other_run = create(:step_run, workflow_run: run, step: other, state: "completed")
    text_asset(run, other_run, "draft.md", "someone else's")

    get_run_page(run)

    assert_inertia_props { |props| props[:editableAssets].map { |r| [ r[:id], r[:content] ] } == [ [ mine.id, "mine" ] ] }
  end

  test "show caps the text it sends at 200 KB per file" do
    run, _approval_run, producer_run = editable_approval_run
    text_asset(run, producer_run, "big.md", "a" * ((200 * 1024) + 1))

    get_run_page(run)

    assert_inertia_props { |props| props[:editableAssets].empty? }
  end

  test "show lists the approvals a For each waits on, keyed by its step run" do
    run, node_run, approval_run = for_each_run_waiting_on_approval

    get_run_page(run)

    assert_inertia_props do |props|
      entries = props[:approvalReviews][node_run.id.to_s.to_sym]
      props[:approvalReviews].keys.map(&:to_s) == [ node_run.id.to_s ] && entries.size == 1 &&
        entries.first.values_at(:index, :approvalStepRunId, :stepName, :canDecide) == [ 0, approval_run.id, "Sign off", true ] &&
        entries.first[:token] == Workflows::ApprovalReview.token(approval_run) &&
        entries.first[:preview].map { |output| output.values_at(:name, :kind, :excerpt) } == [ [ "draft.md", "text", "Hello" ] ]
    end
  end

  test "show sends no approval reviews for a For each with nothing waiting" do
    run, _node_run, approval_run = for_each_run_waiting_on_approval
    approval_run.update_columns(state: "completed")

    get_run_page(run)

    assert_inertia_props { |props| props[:approvalReviews] == {} }
  end

  test "show leaves a For each out when its waiting step has already been decided" do
    run, _node_run, approval_run = for_each_run_waiting_on_approval
    approval_run.update_columns(decision: "approve")

    get_run_page(run)

    assert_inertia_props { |props| props[:approvalReviews] == {} }
  end

  test "show sends no approval reviews for a run without a For each" do
    run, = editable_approval_run

    get_run_page(run)

    assert_inertia_props { |props| props[:approvalReviews] == {} }
  end

  test "show tells a viewer who is not a reviewer that they cannot decide, with the reason" do
    run, node_run, approval_run = for_each_run_waiting_on_approval
    reviewer = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    other = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    [ reviewer, other ].each { |member| @project.add_collaborator(member) }
    approval_run.update_columns(reviewer_user_ids: [ reviewer.id ])
    sign_in_as(other)

    get_run_page(run)

    assert_inertia_props do |props|
      entry = props[:approvalReviews][node_run.id.to_s.to_sym].first
      entry[:canDecide] == false && entry[:refusal] == Approvals::Deciders.refusal(approval_run.reload)
    end
  end

  test "show leaves out an item whose run belongs to another project" do
    run, node_run, approval_run = for_each_run_waiting_on_approval
    foreign = foreign_waiting_child(approval_run.step)
    node_run.update_columns(loop_items: node_run.loop_items + [ { "index" => 1, "key" => "other", "value" => {}, "run_id" => foreign.id } ])

    get_run_page(run)

    assert_inertia_props do |props|
      entries = props[:approvalReviews][node_run.id.to_s.to_sym]
      entries.map { |entry| entry[:childRunId] } == [ approval_run.workflow_run_id ] && foreign.id != approval_run.workflow_run_id
    end
  end

  test "show spends one preview budget across all the For each steps of the run" do
    run, node_run, approval_run = for_each_run_waiting_on_approval
    second_node = with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        create(:step, workflow: @workflow, position: 2, kind: "run_workflow", agent: nil, kind_config: node_run.step.kind_config)
      end
    end
    second_run = create(:step_run, workflow_run: run, step: second_node, state: "running")
    [ node_run, second_run ].each { |loop_run| add_waiting_children(loop_run, approval_run.step, 11) }

    get_run_page(run)

    assert_inertia_props do |props|
      excerpts = props[:approvalReviews].values.flatten.flat_map { |entry| entry[:preview].pluck(:excerpt) }
      excerpts.compact.size == Workflows::ApprovalReview::BUDGET_FILES && excerpts.size > Workflows::ApprovalReview::BUDGET_FILES
    end
  end

  test "show does not build the approval reviews on a partial reload of the run" do
    run, = for_each_run_waiting_on_approval
    Workflows::ApprovalReview.expects(:of).never

    get company_project_workflow_run_path(@project, run),
        headers: { "X-Inertia" => "true", "X-Inertia-Partial-Component" => "Projects/WorkflowRuns/ShowPage",
                   "X-Inertia-Partial-Data" => "run" }

    assert_response :success
    assert_nil response.parsed_body.dig("props", "approvalReviews")
    assert_not_nil response.parsed_body.dig("props", "run")
  end

  test "the run page sends the workflow's steps for its canvas when asked" do
    fetch = create(:step, workflow: @workflow, name: "Fetch", position: 1)
    create(:step, workflow: @workflow, name: "Summarise", position: 2, depends_on_step_ids: [ fetch.id ])
    create(:step, workflow: @workflow, name: "Gone", position: 3, deleted_at: Time.current)
    @workflow.update_columns(current_version_number: 4)
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)

    get company_project_workflow_run_path(@project, run),
        headers: { "X-Inertia" => "true", "X-Inertia-Partial-Component" => "Projects/WorkflowRuns/ShowPage",
                   "X-Inertia-Partial-Data" => "canvas" }

    assert_response :success
    canvas = response.parsed_body.dig("props", "canvas")
    assert_equal [ "Fetch", "Summarise" ], canvas["steps"].pluck("name")
    assert_equal [ fetch.id ], canvas["steps"].second["dependsOnStepIds"]
    assert_equal @workflow.id, canvas["workflowId"]
    assert_nil canvas["ranCurrentVersion"]
  end

  test "the canvas prop says whether the run launched the workflow's current version" do
    create(:step, workflow: @workflow, name: "Fetch", position: 1)
    Versions.save!(@workflow, actor: Versions::Actor.system) { @workflow.update!(description: "one") }
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)
    create(:step_run, :completed, workflow_run: run, step: @workflow.steps.first, workflow_version: @workflow.latest_version)
    Versions.save!(@workflow, actor: Versions::Actor.system) { @workflow.update!(description: "two") }

    get company_project_workflow_run_path(@project, run),
        headers: { "X-Inertia" => "true", "X-Inertia-Partial-Component" => "Projects/WorkflowRuns/ShowPage",
                   "X-Inertia-Partial-Data" => "canvas" }

    assert_equal false, response.parsed_body.dig("props", "canvas", "ranCurrentVersion") # rubocop:disable Minitest/RefuteFalse
  end

  test "the canvas prop is not loaded on the first visit" do
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user)

    get company_project_workflow_run_path(@project, run)

    assert_no_inertia_prop :canvas
    assert_inertia_deferred_props :canvas, group: :canvas
  end

  private

  # The page's existing `includes(workflow: { steps: :sub_steps })` trips Bullet's
  # unused-eager-load check as soon as a run has steps; that is not what these
  # tests exercise, so only this request runs with Bullet off.
  def without_sub_steps_bullet
    Bullet.enable = false
    yield
  ensure
    Bullet.enable = true
  end

  def get_run_page(run)
    without_sub_steps_bullet { get company_project_workflow_run_path(@project, run) }
  end

  def run_with_sent_action(outcome: "succeeded", effect: "write", state: :failed, name: "Invoice")
    server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing #{name}",
                                                     snapshot_tools: [ { "name" => "create_invoice" },
                                                                       { "name" => "list_invoices", "annotations" => { "readOnlyHint" => true } } ])
    tool = effect == "read" ? "list_invoices" : "create_invoice"
    run = create(:workflow_run, state, workflow: @workflow, project: @project, user: @user)
    config = { "target" => "mcp_tool", "mcp_server_id" => server.id, "tool" => tool, "effect" => effect }
    action = with_feature(:workflow_action_steps, true, company: @company) do
      create(:step, workflow: @workflow, position: @workflow.steps.count + 10, name: name, kind: "action", kind_config: config)
    end
    action_run = create(:step_run, :failed, workflow_run: run, step: action)
    ActionCall.create!(step_run: action_run, target_type: "mcp_tool", mcp_server: server, tool_name: tool,
                       effect: effect, arguments: {}, attempted_at: Time.current).finish!(outcome: outcome)
    [ run, action_run ]
  end

  def editable_approval_run(allow_edit: true)
    producer = create(:step, workflow: @workflow, position: 1)
    approval = create(:step, workflow: @workflow, position: 2, kind: "approval", depends_on_step_ids: [ producer.id ],
                             kind_config: allow_edit ? { "allow_edit" => true } : {})
    run = create(:workflow_run, workflow: @workflow, project: @project, user: @user, state: "running")
    producer_run = create(:step_run, workflow_run: run, step: producer, state: "completed")
    approval_run = create(:step_run, workflow_run: run, step: approval, state: "waiting_input")
    [ run, approval_run, producer_run ]
  end

  def text_asset(run, producer_run, name, text, content_type: "text/markdown")
    run.workflow_run_assets.create!(
      name: name, produced_by_step_run: producer_run, content_type: content_type, file_size: text.bytesize,
      file: WorkflowRunAssetUploader.upload(StringIO.new(text), :store)
    )
  end

  def for_each_run_waiting_on_approval(position: 1)
    inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ]
    body = create(:workflow, scope: @project, config: { "inputs" => inputs })
    write = create(:step, workflow: body, position: 1)
    approval = create(:step, workflow: body, position: 2, kind: "approval", agent: nil, name: "Sign off", depends_on_step_ids: [ write.id ])
    node = with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        create(:step, workflow: @workflow, position: position, kind: "run_workflow", agent: nil,
                      kind_config: { "workflow_id" => body.id, "for_each" => { "items" => { "context" => "input.list" } } })
      end
    end
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    node_run = create(:step_run, workflow_run: run, step: node, state: "running")
    child = create(:workflow_run, :running, workflow: body, project: @project, user: @user, parent_step_run: node_run, item_index: 0)
    write_run = create(:step_run, workflow_run: child, step: write, state: "completed")
    approval_run = create(:step_run, workflow_run: child, step: approval, state: "waiting_input")
    text_asset(child, write_run, "draft.md", "Hello")
    node_run.update_columns(loop_items: [ { "index" => 0, "key" => "acme", "value" => {}, "run_id" => child.id } ])
    [ run, node_run, approval_run ]
  end

  def foreign_waiting_child(approval_step)
    other_project = create(:project, company: @company, owner: @user)
    child = create(:workflow_run, :running, workflow: approval_step.workflow, project: other_project, user: @user)
    create(:step_run, workflow_run: child, step: approval_step, state: "waiting_input")
    child
  end

  def add_waiting_children(node_run, approval_step, count)
    write = approval_step.workflow.steps.find_by!(position: 1)
    items = node_run.loop_items.to_a
    count.times do
      child = create(:workflow_run, :running, workflow: approval_step.workflow, project: @project, user: @user, parent_step_run: node_run, item_index: items.size)
      write_run = create(:step_run, workflow_run: child, step: write, state: "completed")
      create(:step_run, workflow_run: child, step: approval_step, state: "waiting_input")
      text_asset(child, write_run, "draft.md", "Hello")
      items << { "index" => items.size, "key" => "k#{items.size}", "value" => {}, "run_id" => child.id }
    end
    node_run.update_columns(loop_items: items)
  end

  def parked_approval
    step = create(:step, workflow: @workflow, position: 3, kind: "approval")
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    [ run, create(:step_run, workflow_run: run, step: step, state: "waiting_input") ]
  end
end
