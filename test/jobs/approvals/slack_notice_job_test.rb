# frozen_string_literal: true

require "test_helper"

module Approvals
  class SlackNoticeJobTest < ActiveJob::TestCase
    include SlackTestHelper

    setup do
      Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
      stub_slack_client!
      company = create(:company)
      admin = create(:user, :admin, company: company)
      @reviewer = create(:user, company: company)
      Integration.create!(provider: :slack, company: company, connected_by: admin, name: "Acme",
                          status: :active, settings: { "team_id" => "T1" }, credentials_data: { "bot_token" => "xoxb-1" })
      ChatIdentity.create!(provider: "slack", workspace_id: "T1", external_user_id: "U_R", user: @reviewer,
                           proof: "slack_sign_in", linked_at: Time.current)
      project = create(:project, company: company, owner: admin)
      workflow = create(:workflow, scope: project)
      run = create(:workflow_run, :running, project: project, workflow: workflow, user: admin)
      step = create(:step, workflow: workflow, position: 1, kind: "approval", agent: nil)
      @step_run = create(:step_run, workflow_run: run, step: step, state: "waiting_input", reviewer_user_ids: [ @reviewer.id ])
    end

    test "sends the notice while the approval is waiting" do
      SlackNoticeJob.perform_now(@step_run.id, [ @reviewer.id ], false)

      assert_equal [ "U_R" ], fake_slack.posted_messages.pluck(:channel)
    end

    test "sends nothing once the step was decided or a revision was asked for" do
      @step_run.update!(state: "completed")
      SlackNoticeJob.perform_now(@step_run.id, [ @reviewer.id ], false)
      @step_run.update!(state: "waiting_input", decision: "revised")
      SlackNoticeJob.perform_now(@step_run.id, [ @reviewer.id ], false)

      assert_empty fake_slack.posted_messages
    end

    test "sends nothing when the step run is gone" do
      SlackNoticeJob.perform_now(0, [ @reviewer.id ], false)

      assert_empty fake_slack.posted_messages
    end
  end
end
