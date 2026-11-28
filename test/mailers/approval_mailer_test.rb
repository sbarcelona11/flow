# frozen_string_literal: true

require "test_helper"

class ApprovalMailerTest < ActionMailer::TestCase
  setup do
    company = create(:company)
    @admin = create(:user, :admin, company: company)
    @ana = create(:user, company: company, email: "ana@example.com")
    @project = create(:project, company: company, owner: @admin)
    @workflow = create(:workflow, scope: @project, name: "Weekly report")
    @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @admin)
    step = create(:step, workflow: @workflow, position: 1, kind: "approval", agent: nil, name: "Sign off")
    @step_run = create(:step_run, workflow_run: @run, step: step, state: "waiting_input", reviewer_user_ids: [ @ana.id ])
  end

  test "requested" do
    mail = ApprovalMailer.requested(@ana, @step_run)

    assert_equal [ "ana@example.com" ], mail.to
    assert_equal "Approval needed: Sign off in Weekly report", mail.subject
    assert_includes mail.html_part.decoded, "/workflow_runs/#{@run.id}"
    assert_includes mail.text_part.decoded, "/workflow_runs/#{@run.id}"
    assert_includes mail.text_part.decoded, "Sign off"
  end

  test "reminder" do
    mail = ApprovalMailer.reminder(@ana, @step_run)

    assert_equal "Reminder: approval needed: Sign off in Weekly report", mail.subject
    assert_includes mail.html_part.decoded, "/workflow_runs/#{@run.id}"
    assert_includes mail.text_part.decoded, "/workflow_runs/#{@run.id}"
  end
end
