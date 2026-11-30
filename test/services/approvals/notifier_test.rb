# frozen_string_literal: true

require "test_helper"

module Approvals
  class NotifierTest < ActiveJob::TestCase
    include ActionMailer::TestHelper
    include SlackTestHelper

    setup do
      Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
      stub_slack_client!
      company = create(:company)
      admin = create(:user, :admin, company: company)
      @ana = create(:user, company: company)
      Integration.create!(provider: :slack, company: company, connected_by: admin, name: "Acme",
                          status: :active, settings: { "team_id" => "T1" }, credentials_data: { "bot_token" => "xoxb-1" })
      ChatIdentity.create!(provider: "slack", workspace_id: "T1", external_user_id: "U_ANA", user: @ana,
                           proof: "slack_sign_in", linked_at: Time.current)
      project = create(:project, company: company, owner: admin)
      workflow = create(:workflow, scope: project)
      run = create(:workflow_run, :running, project: project, workflow: workflow, user: admin)
      step = create(:step, workflow: workflow, position: 1, kind: "approval", agent: nil, name: "Review")
      @step_run = create(:step_run, workflow_run: run, step: step, state: "waiting_input", reviewer_user_ids: [ @ana.id ])
    end

    test "opened sends the email and the Slack DM" do
      assert_emails 1 do
        perform_enqueued_jobs { Notifier.opened(@step_run, timeout_seconds: 3600, on_timeout: "skip") }
      end
      assert_equal [ "U_ANA" ], fake_slack.posted_messages.pluck(:channel)
    end

    test "a Slack failure leaves email and the step untouched" do
      fake_slack.send_error = Slack::Client::Error.new("channel_not_found")
      assert_emails 1 do
        perform_enqueued_jobs { Notifier.opened(@step_run, timeout_seconds: 3600, on_timeout: "fail") }
      end
      assert_equal "waiting_input", @step_run.reload.state
    end
  end
end
