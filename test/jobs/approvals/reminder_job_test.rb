# frozen_string_literal: true

require "test_helper"

module Approvals
  class ReminderJobTest < ActiveJob::TestCase
    include ActionMailer::TestHelper

    setup do
      company = create(:company)
      admin = create(:user, :admin, company: company)
      @ana = create(:user, company: company)
      @bo = create(:user, company: company)
      project = create(:project, company: company, owner: admin)
      workflow = create(:workflow, scope: project)
      run = create(:workflow_run, :running, project: project, workflow: workflow, user: admin)
      step = create(:step, workflow: workflow, position: 1, kind: "approval", agent: nil)
      @step_run = create(:step_run, workflow_run: run, step: step, state: "waiting_input", reviewer_user_ids: [ @ana.id, @bo.id ])
    end

    test "reminds while waiting" do
      project = @step_run.workflow_run.project
      [ @ana, @bo ].each { |user| project.add_collaborator(user) }
      assert_enqueued_emails(2) { ReminderJob.perform_now(@step_run.id) }
    end

    test "skips a reviewer who lost access" do
      @step_run.workflow_run.project.add_collaborator(@ana)
      assert_enqueued_emails(1) { ReminderJob.perform_now(@step_run.id) }
    end

    test "says nothing once decided" do
      @step_run.update!(state: "completed")
      assert_no_enqueued_emails { ReminderJob.perform_now(@step_run.id) }
    end

    test "says nothing once a revision was asked for" do
      @step_run.update!(decision: "revised")
      assert_no_enqueued_emails { ReminderJob.perform_now(@step_run.id) }
    end

    test "says nothing when the step run is gone" do
      assert_no_enqueued_emails { ReminderJob.perform_now(0) }
    end
  end
end
