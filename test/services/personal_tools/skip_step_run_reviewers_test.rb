# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class SkipStepRunReviewersTest < ActiveSupport::TestCase
    setup do
      @company = create(:company)
      @admin = create(:user, :admin, company: @company)
      @starter = create(:user, company: @company)
      @ana = create(:user, company: @company)
      @project = create(:project, company: @company, owner: @admin)
      [ @starter, @ana ].each { |user| @project.add_collaborator(user) }
      @workflow = create(:workflow, scope: @project)
      @run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @starter)
      step = create(:step, workflow: @workflow, position: 1, kind: "approval", agent: nil)
      @step_run = create(:step_run, workflow_run: @run, step: step, state: "waiting_input", reviewer_user_ids: [ @ana.id ])
    end

    def execute(user)
      SkipStepRun.new(params: { project_id: @project.id, run_id: @run.id }, user: user).execute
    end

    test "the starter can't skip a named approval through MCP" do
      TemporalService.expects(:send_signal).never

      result = execute(@starter)

      assert_equal 1, result[:exit_code]
      assert_includes result[:stderr], Approvals::Deciders.refusal(@step_run)
      assert_equal "waiting_input", @step_run.reload.state
    end

    test "the starter can't skip a named approval that has not opened" do
      @step_run.step.update!(kind_config: @step_run.step.kind_config.merge("reviewers" => [ { "type" => "user", "id" => @ana.id } ]))
      @step_run.update!(state: "pending", reviewer_user_ids: nil)
      TemporalService.expects(:send_signal).never

      result = execute(@starter)

      assert_equal 1, result[:exit_code]
      assert_equal "pending", @step_run.reload.state
    end

    test "an admin can skip it" do
      TemporalService.stubs(:send_signal).returns({ ok: true })

      execute(@admin)

      assert_equal "skipped", @step_run.reload.state
    end
  end
end
