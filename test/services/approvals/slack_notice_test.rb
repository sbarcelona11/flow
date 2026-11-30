# frozen_string_literal: true

require "test_helper"

module Approvals
  class SlackNoticeTest < ActiveSupport::TestCase
    include SlackTestHelper

    setup do
      Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
      stub_slack_client!
      @company = create(:company)
      admin = create(:user, :admin, company: @company)
      @a, @b, @c = create_list(:user, 3, company: @company)
      Integration.create!(provider: :slack, company: @company, connected_by: admin, name: "Acme",
                          status: :active, settings: { "team_id" => "T1" }, credentials_data: { "bot_token" => "xoxb-1" })
      other = create(:company)
      Integration.create!(provider: :slack, company: other, connected_by: create(:user, :admin, company: other), name: "Other",
                          status: :active, settings: { "team_id" => "T2" }, credentials_data: { "bot_token" => "xoxb-2" })
      link(@a, "T1", "U_A")
      link(@c, "T2", "U_C")
      @project = create(:project, company: @company, owner: admin)
      @workflow = create(:workflow, scope: @project, name: "Monthly report")
      @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: admin,
                                             shared_context: { "secret" => "run-input-secret" })
      step = create(:step, workflow: @workflow, position: 1, kind: "approval", agent: nil, name: "Review")
      @step_run = create(:step_run, workflow_run: @run, step: step, state: "waiting_input",
                                    reviewer_user_ids: [ @a.id, @b.id, @c.id ])
    end

    test "only linked reviewers in the company's workspace get a DM" do
      assert_equal 1, SlackNotice.deliver(@step_run, user_ids: [ @a.id, @b.id, @c.id ])
      assert_equal [ "U_A" ], fake_slack.posted_messages.pluck(:channel)
      assert_equal "xoxb-1", fake_slack.posted_messages.sole[:token]
    end

    test "the opened text names the workflow, the step and the run" do
      SlackNotice.deliver(@step_run, user_ids: [ @a.id ])
      assert_equal "Monthly report is waiting for your review at Review. #{run_url}", fake_slack.posted_messages.sole[:text]
    end

    test "the reminder text says so" do
      SlackNotice.deliver(@step_run, user_ids: [ @a.id ], reminder: true)
      assert_equal "Reminder: Monthly report is still waiting for your review at Review. #{run_url}",
                   fake_slack.posted_messages.sole[:text]
    end

    test "names are escaped and nothing from the run is sent" do
      @workflow.update!(name: "<https://evil.test|click> & co")
      @step_run.step.update!(name: "<!channel>")
      Actions::OutputWriter.write!(step_run: @step_run, name: "kpi-narrative.md", payload: "draft-narrative-text")
      SlackNotice.deliver(@step_run, user_ids: [ @a.id ])
      text = fake_slack.posted_messages.sole[:text]
      assert_equal "&lt;https://evil.test|click&gt; &amp; co is waiting for your review at &lt;!channel&gt;. #{run_url}", text
      assert_not_includes text, "run-input-secret"
      assert_not_includes text, "xoxb"
      assert_not_includes text, "draft-narrative-text"
    end

    test "a reviewer is told once per event, the reminder is its own event" do
      SlackNotice.deliver(@step_run, user_ids: [ @a.id, @a.id ])
      assert_equal 0, SlackNotice.deliver(@step_run, user_ids: [ @a.id ])
      assert_equal 1, SlackNotice.deliver(@step_run, user_ids: [ @a.id ], reminder: true)
      assert_equal 2, fake_slack.posted_messages.size
    end

    test "a Slack failure is not raised and sends nothing" do
      fake_slack.send_error = Slack::Client::Error.new("channel_not_found")
      assert_equal 0, SlackNotice.deliver(@step_run, user_ids: [ @a.id ])
    end

    test "an unexpected error for one reviewer does not stop the others" do
      link(@b, "T1", "U_B")
      Slack::Notifier.stubs(:post).raises(RuntimeError, "boom").then.returns(Slack::Notifier::Result.new(errors: [], delivered: 1))
      assert_equal 1, SlackNotice.deliver(@step_run, user_ids: [ @a.id, @b.id ])
    end

    private

    def link(user, team, slack_id)
      ChatIdentity.create!(provider: "slack", workspace_id: team, external_user_id: slack_id, user: user,
                           proof: "slack_sign_in", linked_at: Time.current)
    end

    def run_url
      Rails.application.routes.url_helpers.company_project_workflow_run_url(@project, @run, company_slug: @company.slug,
                                                       host: Settings.domain, protocol: Settings.protocol)
    end
  end
end
