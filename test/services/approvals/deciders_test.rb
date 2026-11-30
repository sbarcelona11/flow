# frozen_string_literal: true

require "test_helper"

module Approvals
  class DecidersTest < ActiveSupport::TestCase
    setup do
      @company = create(:company)
      @admin = create(:user, :admin, company: @company)
      @starter = create(:user, company: @company)
      @ana = create(:user, company: @company)
      @bo = create(:user, company: @company)
      @project = create(:project, company: @company, owner: @admin)
      [ @starter, @ana, @bo ].each { |user| @project.add_collaborator(user) }
      @team = create(:project_team, project: @project)
      create(:project_team_member, project_team: @team, user: @bo)
      @workflow = create(:workflow, scope: @project)
      @run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @starter)
      @step = create(:step, workflow: @workflow, position: 1, kind: "approval", agent: nil)
      @step_run = create(:step_run, workflow_run: @run, step: @step, state: "waiting_input")
    end

    test "listed reviewers and admins decide, the starter does not" do
      @step_run.update!(reviewer_user_ids: Approvals::Deciders.resolve(@project, [ { "type" => "user", "id" => @ana.id }, { "type" => "team", "id" => @team.id } ]))
      assert_equal [ @ana.id, @bo.id ].sort, @step_run.reviewer_user_ids
      assert Approvals::Deciders.may_decide?(@step_run, @ana)
      assert Approvals::Deciders.may_decide?(@step_run, @bo)
      assert Approvals::Deciders.may_decide?(@step_run, @admin)
      refute Approvals::Deciders.may_decide?(@step_run, @starter)
      assert_equal "Only #{@ana.name}, #{@bo.name} or a company admin can decide this approval.", Approvals::Deciders.refusal(@step_run)
    end

    test "an approval open before deploy keeps today's rule" do
      assert_nil @step_run.reviewer_user_ids
      assert Approvals::Deciders.may_decide?(@step_run, @starter)
      refute Approvals::Deciders.may_decide?(@step_run, @ana)
      assert_nil Approvals::Deciders.awaited_names(@step_run)
    end

    test "a reviewer who lost access can't decide, and an empty list leaves admins" do
      @step_run.update!(reviewer_user_ids: [ @ana.id ])
      @project.remove_collaborator(@ana)
      refute Approvals::Deciders.may_decide?(@step_run, @ana)
      @step_run.update!(reviewer_user_ids: [])
      assert Approvals::Deciders.may_decide?(@step_run, @admin)
      refute Approvals::Deciders.may_decide?(@step_run, @starter)
      assert_equal "Only a company admin can decide this approval: none of its reviewers can still decide.", Approvals::Deciders.refusal(@step_run)
    end

    test "resolve keeps only people who can decide in the project, once and sorted" do
      outsider = create(:user, company: @company)
      other_company_user = create(:user)
      ids = Approvals::Deciders.resolve(@project, [ { "type" => "user", "id" => @bo.id }, { "type" => "user", "id" => @ana.id },
                                                     { "type" => "user", "id" => @ana.id }, { "type" => "user", "id" => outsider.id },
                                                     { "type" => "user", "id" => other_company_user.id }, { "type" => "team", "id" => 0 } ])
      assert_equal [ @ana.id, @bo.id ].sort, ids
    end

    test "may_act applies the approval rule to approvals and the run rule to any other step" do
      agent_step = create(:step, workflow: @workflow, position: 2)
      agent_run = create(:step_run, workflow_run: @run, step: agent_step, state: "running")
      @step_run.update!(reviewer_user_ids: [ @ana.id ])
      assert Approvals::Deciders.may_act?(@step_run, @ana)
      refute Approvals::Deciders.may_act?(@step_run, @starter)
      refute Approvals::Deciders.may_act?(agent_run, @ana)
      assert Approvals::Deciders.may_act?(agent_run, @starter)
    end

    test "reviewer_on is true only while a listed approval waits" do
      @step_run.update!(reviewer_user_ids: [ @ana.id ])
      assert Approvals::Deciders.reviewer_on?(@run, @ana)
      refute Approvals::Deciders.reviewer_on?(@run, @bo)
      refute Approvals::Deciders.reviewer_on?(@run, nil)
      @step_run.update!(state: "completed")
      refute Approvals::Deciders.reviewer_on?(@run, @ana)
    end

    test "options lists the people and teams a reviewer can be picked from" do
      options = Approvals::Deciders.options(@project)
      assert_includes options[:users].map { |u| u[:id] }, @ana.id
      assert_equal [ { id: @team.id, name: @team.name } ], options[:teams]
    end

    test "portable keeps notify on request and still drops the reviewers" do
      config = { "timeout_seconds" => 60, "reviewers" => [ { "type" => "user", "id" => 1 } ], "notify" => false }
      assert_equal({ "timeout_seconds" => 60, "notify" => false }, Approvals::Deciders.portable(config, keep_notify: true))
    end

    test "portable drops the reviewers and notify" do
      config = { "timeout_seconds" => 60, "reviewers" => [ { "type" => "user", "id" => 1 } ], "notify" => false }
      assert_equal({ "timeout_seconds" => 60 }, Approvals::Deciders.portable(config))
    end
  end
end
