# frozen_string_literal: true

require "test_helper"

module Approvals
  class ReminderJobTest < ActiveJob::TestCase
    include ActionMailer::TestHelper
    include SlackTestHelper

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

    test "the reminder also goes to Slack for reviewers who may still decide" do
      Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
      stub_slack_client!
      project = @step_run.workflow_run.project
      Integration.create!(provider: :slack, company: project.company, connected_by: project.owner, name: "Acme",
                          status: :active, settings: { "team_id" => "T1" }, credentials_data: { "bot_token" => "xoxb-1" })
      [ @ana, @bo ].each do |user|
        ChatIdentity.create!(provider: "slack", workspace_id: "T1", external_user_id: "U_#{user.id}", user: user,
                             proof: "slack_sign_in", linked_at: Time.current)
      end
      project.add_collaborator(@ana)
      perform_enqueued_jobs { ReminderJob.perform_now(@step_run.id) }
      message = fake_slack.posted_messages.sole
      assert_equal "U_#{@ana.id}", message[:channel]
      assert message[:text].start_with?("Reminder: ")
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
