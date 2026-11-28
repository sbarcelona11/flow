# frozen_string_literal: true

require "test_helper"

module Activities
  module Workflow
    class OpenApprovalReviewersTest < ActiveSupport::TestCase
      include ActionMailer::TestHelper

      setup do
        @company = create(:company)
        @admin = create(:user, :admin, company: @company)
        @ana = create(:user, company: @company)
        @bo = create(:user, company: @company)
        @project = create(:project, company: @company, owner: @admin)
        [ @ana, @bo ].each { |user| @project.add_collaborator(user) }
        @workflow = create(:workflow, scope: @project)
        @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @admin)
        step = create(:step, workflow: @workflow, position: 1, kind: "approval", agent: nil)
        @step_run = create(:step_run, workflow_run: @run, step: step)
        @reviewers = [ { "type" => "user", "id" => @ana.id }, { "type" => "user", "id" => @bo.id } ]
        Rails.logger.stubs(:info)
      end

      test "opening freezes the reviewers and mails each one once" do
        config = { "timeout_seconds" => 7200, "on_timeout" => "fail", "reviewers" => @reviewers }
        freeze_time do
          assert_enqueued_emails 2 do
            OpenApprovalActivity.new.execute("step_run_id" => @step_run.id, "kind_config" => config)
          end
          assert_enqueued_with(job: Approvals::ReminderJob, args: [ @step_run.id ], at: 1.hour.from_now)
        end
        assert_equal [ @ana.id, @bo.id ].sort, @step_run.reload.reviewer_user_ids
        assert_no_enqueued_emails { OpenApprovalActivity.new.execute("step_run_id" => @step_run.id, "kind_config" => config) }
      end

      test "a replayed open does not change the frozen list" do
        config = { "timeout_seconds" => 7200, "on_timeout" => "fail", "reviewers" => @reviewers }
        OpenApprovalActivity.new.execute("step_run_id" => @step_run.id, "kind_config" => config)
        frozen = @step_run.reload.reviewer_user_ids

        OpenApprovalActivity.new.execute("step_run_id" => @step_run.id,
                                         "kind_config" => config.merge("reviewers" => [ { "type" => "user", "id" => @admin.id } ]))

        assert_equal frozen, @step_run.reload.reviewer_user_ids
      end

      test "no reminder when the approval skips on timeout" do
        config = { "timeout_seconds" => 7200, "on_timeout" => "skip", "reviewers" => @reviewers }
        assert_enqueued_emails 2 do
          assert_no_enqueued_jobs(only: Approvals::ReminderJob) do
            OpenApprovalActivity.new.execute("step_run_id" => @step_run.id, "kind_config" => config)
          end
        end
      end

      test "notify false freezes the list and sends nothing" do
        config = { "timeout_seconds" => 7200, "on_timeout" => "fail", "reviewers" => @reviewers, "notify" => false }
        assert_no_enqueued_emails do
          assert_no_enqueued_jobs(only: Approvals::ReminderJob) do
            OpenApprovalActivity.new.execute("step_run_id" => @step_run.id, "kind_config" => config)
          end
        end
        assert_equal [ @ana.id, @bo.id ].sort, @step_run.reload.reviewer_user_ids
      end

      test "an approval without reviewers stays as today" do
        config = { "timeout_seconds" => 7200, "on_timeout" => "fail" }
        result = nil
        assert_no_enqueued_emails do
          assert_no_enqueued_jobs(only: Approvals::ReminderJob) do
            result = OpenApprovalActivity.new.execute("step_run_id" => @step_run.id, "kind_config" => config)
          end
        end
        assert_nil @step_run.reload.reviewer_user_ids
        assert_equal({ "timeout_seconds" => 7200, "on_timeout" => "fail" }, result)
      end

      test "the return value is the same with reviewers" do
        config = { "timeout_seconds" => 7200, "on_timeout" => "fail", "reviewers" => @reviewers }
        result = OpenApprovalActivity.new.execute("step_run_id" => @step_run.id, "kind_config" => config)
        assert_equal({ "timeout_seconds" => 7200, "on_timeout" => "fail" }, result)
      end
    end
  end
end
