# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::WorkflowRunsNamedReviewersTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @admin = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @starter = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @ana = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @admin)
    [ @starter, @ana ].each { |user| @project.add_collaborator(user) }
    @workflow = create(:workflow, scope: @project)
    @run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @starter)
    approval = create(:step, workflow: @workflow, position: 1, kind: "approval", agent: nil, kind_config: { "allow_edit" => true })
    agent = create(:step, workflow: @workflow, position: 2)
    @approval_run = create(:step_run, workflow_run: @run, step: approval, state: "waiting_input", reviewer_user_ids: [ @ana.id ])
    @agent_run = create(:step_run, workflow_run: @run, step: agent, state: "running")
    TemporalService.stubs(:send_signal).returns({ ok: true })
  end

  teardown { Bullet.enable = true }

  test "a reviewer who did not start the run approves" do
    sign_in_as(@ana)

    post approve_step_company_project_workflow_run_path(@project, @run), params: { step_run_id: @approval_run.id }

    assert_redirected_to company_project_workflow_run_path(@project, @run)
    assert_nil flash[:alert]
    assert_equal "completed", @approval_run.reload.state
  end

  test "the starter is refused with the reviewers' names" do
    sign_in_as(@starter)
    TemporalService.expects(:send_signal).never

    post approve_step_company_project_workflow_run_path(@project, @run), params: { step_run_id: @approval_run.id }

    assert_equal Approvals::Deciders.refusal(@approval_run), flash[:alert]
    assert_equal "waiting_input", @approval_run.reload.state
  end

  test "the starter can't reject, revise or skip either" do
    sign_in_as(@starter)
    TemporalService.expects(:send_signal).never

    post reject_step_company_project_workflow_run_path(@project, @run), params: { step_run_id: @approval_run.id }
    post revise_step_company_project_workflow_run_path(@project, @run), params: { step_run_id: @approval_run.id, instruction: "x" }
    post skip_step_company_project_workflow_run_path(@project, @run), params: { step_run_id: @approval_run.id }

    assert_equal [ "waiting_input", nil ], [ @approval_run.reload.state, @approval_run.decision ]
  end

  test "a reviewer who did not start the run can't skip an agent step" do
    sign_in_as(@ana)
    TemporalService.expects(:send_signal).never

    post skip_step_company_project_workflow_run_path(@project, @run), params: { step_run_id: @agent_run.id }

    assert_equal "running", @agent_run.reload.state
  end

  test "a reviewer can't approve an agent step of the run" do
    sign_in_as(@ana)
    @agent_run.update!(state: "waiting_input")
    WorkflowService.expects(:approve_step).never

    post approve_step_company_project_workflow_run_path(@project, @run), params: { step_run_id: @agent_run.id }

    assert flash[:alert].present?
    assert_equal "waiting_input", @agent_run.reload.state
  end

  test "a reviewer can't reject or revise an agent step, nor cancel or retry the run" do
    sign_in_as(@ana)
    @agent_run.update!(state: "waiting_input")
    TemporalService.expects(:send_signal).never

    post reject_step_company_project_workflow_run_path(@project, @run), params: { step_run_id: @agent_run.id }
    post cancel_company_project_workflow_run_path(@project, @run)
    post retry_step_company_project_workflow_run_path(@project, @run), params: { step_run_id: @agent_run.id }

    assert_equal "waiting_input", @agent_run.reload.state
    assert_equal "running", @run.reload.state
  end

  test "a viewer reviewer who lost write access is refused" do
    @company.company_memberships.find_by(user: @ana).update!(role: :viewer)
    sign_in_as(@ana)

    post approve_step_company_project_workflow_run_path(@project, @run), params: { step_run_id: @approval_run.id }

    assert_equal "waiting_input", @approval_run.reload.state
  end

  test "the page props name who is awaited and who can decide" do
    sign_in_as(@ana)

    Bullet.enable = false
    get company_project_workflow_run_path(@project, @run)

    assert_inertia_props do |props|
      row = props[:run][:stepRuns].find { |sr| sr[:id] == @approval_run.id }
      row[:canDecide] == true && row[:awaitedReviewers] == [ @ana.name ]
    end
  end

  test "the starter sees the approval but can't decide it" do
    sign_in_as(@starter)

    Bullet.enable = false
    get company_project_workflow_run_path(@project, @run)

    assert_inertia_props do |props|
      row = props[:run][:stepRuns].find { |sr| sr[:id] == @approval_run.id }
      row[:canDecide] == false && row[:awaitedReviewers] == [ @ana.name ]
    end
  end

  test "the starter can't skip a named approval before it opens" do
    @step_run_step = @approval_run.step
    @step_run_step.update!(kind_config: @step_run_step.kind_config.merge("reviewers" => [ { "type" => "user", "id" => @ana.id } ]))
    pending = create(:step_run, workflow_run: @run, step: @step_run_step, state: "pending")
    sign_in_as(@starter)
    TemporalService.expects(:send_signal).never

    post skip_step_company_project_workflow_run_path(@project, @run), params: { step_run_id: pending.id }

    assert_equal "pending", pending.reload.state
    assert flash[:alert].present?
  end

  test "changing the step's kind mid-run does not let the starter approve the open approval as an agent step" do
    @approval_run.update!(approval_snapshot: { "reviewers" => [ { "type" => "user", "id" => @ana.id } ] })
    @approval_run.step.update_columns(kind: "agent", kind_config: {})
    sign_in_as(@starter)
    WorkflowService.expects(:approve_step).never

    post approve_step_company_project_workflow_run_path(@project, @run), params: { step_run_id: @approval_run.id }

    assert_equal Approvals::Deciders.refusal(@approval_run.reload), flash[:alert]
    assert_equal "waiting_input", @approval_run.state
  end
end
