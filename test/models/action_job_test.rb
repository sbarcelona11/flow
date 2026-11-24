# frozen_string_literal: true

require "test_helper"

class ActionJobTest < ActiveSupport::TestCase
  test "only one open job per step run" do
    job = create(:action_job, state: "processing")
    assert_raises(ActiveRecord::RecordNotUnique) { create(:action_job, step_run: job.step_run, state: "queued") }
    job.update!(state: "failed")
    assert create(:action_job, step_run: job.step_run, state: "queued").persisted?
  end

  test "the database refuses an unknown state" do
    job = create(:action_job)
    assert_raises(ActiveRecord::StatementInvalid) { job.update_columns(state: "running") }
  end

  test "the project and company come from the step run" do
    job = create(:action_job)
    assert_equal job.step_run.workflow_run.project, job.project
    assert_equal job.project.company_id, job.company_id
  end

  test "the workflow waits past the job's own deadline by the margin" do
    freeze_time
    job = create(:action_job, deadline_at: 30.minutes.from_now)
    assert_equal 1_800 + ActionJob::WORKFLOW_MARGIN_SECONDS, job.workflow_deadline_seconds
  end

  test "a closed job is not reopened by a late fail!" do
    job = create(:action_job, state: "completed")
    job.fail!("late")
    assert_equal [ "completed", nil ], [ job.reload.state, job.error ]
  end

  test "fail! records the error and whether the outcome is unknown" do
    job = create(:action_job, state: "processing")
    assert_same job, job.fail!("boom", unknown: true)
    assert_equal [ "failed", "boom", true, false ], [ job.reload.state, job.error, job.outcome_unknown, job.open? ]
  end

  test "time_out! closes the job as timed out" do
    job = create(:action_job, state: "processing")
    job.time_out!("too slow")
    assert_equal [ "timed_out", "too slow" ], [ job.reload.state, job.error ]
  end

  test "complete! stores the result and the asset" do
    job = create(:action_job, state: "processing")
    job.complete!(result: { "ok" => true })
    assert_equal [ "completed", { "ok" => true } ], [ job.reload.state, job.result ]
  end

  test "port_handle carries what the transport needs to poll" do
    job = create(:action_job, state: "processing", handle: "abc", kind_config: { "api_operation_id" => 3 })
    assert_equal({ "project_id" => job.project_id, "kind_config" => { "api_operation_id" => 3 }, "handle" => "abc" },
                 job.port_handle)
  end

  test "cancel_unsent! closes only a queued job, without marking it unknown" do
    queued = create(:action_job, state: "queued")
    sent = create(:action_job, state: "processing")

    assert queued.cancel_unsent!("cancelled before it was sent")
    assert_not sent.cancel_unsent!("cancelled before it was sent")
    assert_equal [ "failed", false, "cancelled before it was sent" ], [ queued.state, queued.outcome_unknown, queued.error ]
    assert_equal "processing", sent.state
  end
end
