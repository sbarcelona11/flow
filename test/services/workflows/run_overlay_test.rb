# frozen_string_literal: true

require "test_helper"

class Workflows::RunOverlayTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
    @live = create(:workflow, scope: @project)
    @fetch = create(:step, workflow: @live, name: "Fetch", position: 1)
    @write = create(:step, workflow: @live, name: "Write", position: 2)
    @draft = create(:workflow, scope: @project, name: @live.name, draft_of: @live)
    @draft_fetch = create(:step, workflow: @draft, name: "Fetch", position: 1, origin_step_id: @fetch.id)
    @draft_write = create(:step, workflow: @draft, name: "Write", position: 2, origin_step_id: @write.id)
  end

  test "maps a draft test run onto the live workflow's steps" do
    added = create(:step, workflow: @draft, name: "Added in the draft", position: 3)
    run = create(:workflow_run, :running, workflow: @draft, project: @project)
    on_fetch = create(:step_run, :completed, workflow_run: run, step: @draft_fetch)
    on_added = create(:step_run, :running, workflow_run: run, step: added)

    overlay = Workflows::RunOverlay.call(run: run, shown: @live)

    assert_equal({ "id" => run.id, "state" => "running", "live" => true, "draftTest" => true, "workflowVersionNumbers" => [], "ranCurrentVersion" => nil },
                 overlay["run"])
    rows = overlay["stepRuns"].index_by { |row| row["id"] }
    assert_equal @fetch.id, rows[on_fetch.id]["canvasStepId"]
    assert_equal "completed", rows[on_fetch.id]["state"]
    assert_nil rows[on_added.id]["canvasStepId"]
    assert_equal "Added in the draft", rows[on_added.id]["stepName"]
  end

  test "maps a live run onto the draft's steps" do
    @draft_write.update!(deleted_at: Time.current)
    Versions.save!(@live, actor: Versions::Actor.system) { @live.update!(description: "v") }
    run = create(:workflow_run, :failed, workflow: @live, project: @project)
    on_fetch = create(:step_run, :completed, workflow_run: run, step: @fetch, workflow_version: @live.latest_version)
    on_write = create(:step_run, :failed, workflow_run: run, step: @write, error_message: "Timed out")

    overlay = Workflows::RunOverlay.call(run: run, shown: @draft)

    assert_equal false, overlay["run"]["live"] # rubocop:disable Minitest/RefuteFalse
    assert_equal false, overlay["run"]["draftTest"] # rubocop:disable Minitest/RefuteFalse
    assert_equal [ @live.latest_version.number ], overlay["run"]["workflowVersionNumbers"]
    rows = overlay["stepRuns"].index_by { |row| row["id"] }
    assert_equal @draft_fetch.id, rows[on_fetch.id]["canvasStepId"]
    assert_nil rows[on_write.id]["canvasStepId"]
    assert_equal "Timed out", rows[on_write.id]["errorMessage"]
  end

  test "leaves a step run whose step is gone without a canvas step" do
    run = create(:workflow_run, :completed, workflow: @live, project: @project)
    first = create(:step_run, :failed, workflow_run: run, step: @fetch)
    retried = create(:step_run, :completed, workflow_run: run, step: @fetch)
    on_write = create(:step_run, :completed, workflow_run: run, step: @write)
    @write.update!(deleted_at: Time.current)

    overlay = Workflows::RunOverlay.call(run: run, shown: @live)

    assert_equal [ first.id, retried.id, on_write.id ], overlay["stepRuns"].pluck("id")
    assert_equal [ @fetch.id, @fetch.id, nil ], overlay["stepRuns"].pluck("canvasStepId")
    assert_equal "Write", overlay["stepRuns"].last["stepName"]
  end

  test "carries the run's outputs and its cable stream" do
    run = create(:workflow_run, :completed, workflow: @live, project: @project)
    step_run = create(:step_run, :completed, workflow_run: run, step: @fetch)
    asset = create(:workflow_run_asset, workflow_run: run, produced_by_step_run: step_run, name: "report.md")

    overlay = Workflows::RunOverlay.call(run: run, shown: @live)

    assert_equal [ asset.id ], overlay["assets"].pluck("id")
    assert_equal step_run.id, overlay["assets"].first["producedByStepRunId"]
    assert_equal "Fetch", overlay["assets"].first["stepName"]
    assert_equal InertiaCable::Streams::StreamName.signed_stream_name(run), overlay["cableStream"]
  end

  test "names the reviewers an approval waits for" do
    reviewer = create(:user, name: "Ada")
    run = create(:workflow_run, :running, workflow: @live, project: @project)
    create(:step_run, workflow_run: run, step: @fetch, state: "waiting_input", reviewer_user_ids: [ reviewer.id ])

    overlay = Workflows::RunOverlay.call(run: run, shown: @live)

    assert_equal [ "Ada" ], overlay["stepRuns"].sole["awaitedReviewers"]
  end

  test "knows nothing of staleness for a run that launched no agent session" do
    run = create(:workflow_run, :completed, workflow: @live, project: @project)
    create(:step_run, :completed, workflow_run: run, step: @fetch)

    assert_nil Workflows::RunOverlay.call(run: run, shown: @live)["run"]["ranCurrentVersion"]
  end

  test "says a same-record run launched the current version, or an earlier one" do
    Versions.save!(@live, actor: Versions::Actor.system) { @live.update!(description: "one") }
    run = create(:workflow_run, :completed, workflow: @live, project: @project)
    create(:step_run, :completed, workflow_run: run, step: @fetch, workflow_version: @live.latest_version)

    assert_equal true, Workflows::RunOverlay.call(run: run, shown: @live)["run"]["ranCurrentVersion"] # rubocop:disable Minitest/AssertTruthy

    Versions.save!(@live, actor: Versions::Actor.system) { @live.update!(description: "two") }

    assert_equal false, Workflows::RunOverlay.call(run: run.reload, shown: @live.reload)["run"]["ranCurrentVersion"] # rubocop:disable Minitest/RefuteFalse
  end

  test "compares a draft test run with the draft's own versions, not the live workflow's" do
    Versions.save!(@live, actor: Versions::Actor.system) { @live.update!(description: "live one") }
    Versions.save!(@live, actor: Versions::Actor.system) { @live.update!(description: "live two") }
    Versions.save!(@draft, actor: Versions::Actor.system) { @draft.update!(description: "draft one") }
    run = create(:workflow_run, :completed, workflow: @draft, project: @project)
    create(:step_run, :completed, workflow_run: run, step: @draft_fetch, workflow_version: @draft.latest_version)

    assert_equal true, Workflows::RunOverlay.call(run: run, shown: @live.reload)["run"]["ranCurrentVersion"] # rubocop:disable Minitest/AssertTruthy

    Versions.save!(@draft, actor: Versions::Actor.system) { @draft.update!(description: "draft two") }

    assert_equal false, Workflows::RunOverlay.call(run: run.reload, shown: @live.reload)["run"]["ranCurrentVersion"] # rubocop:disable Minitest/RefuteFalse
  end

  test "compares a live run, seen from the draft, with the live workflow's own versions" do
    Versions.save!(@live, actor: Versions::Actor.system) { @live.update!(description: "live one") }
    Versions.save!(@draft, actor: Versions::Actor.system) { @draft.update!(description: "draft one") }
    Versions.save!(@draft, actor: Versions::Actor.system) { @draft.update!(description: "draft two") }
    run = create(:workflow_run, :completed, workflow: @live, project: @project)
    create(:step_run, :completed, workflow_run: run, step: @fetch, workflow_version: @live.latest_version)

    assert_equal true, Workflows::RunOverlay.call(run: run, shown: @draft.reload)["run"]["ranCurrentVersion"] # rubocop:disable Minitest/AssertTruthy
  end

  test "loading the overlay runs a fixed number of queries" do
    reviewer = create(:user)
    [ overlay_run(1, reviewer), overlay_run(5, reviewer) ].each do |created|
      run = WorkflowRun.find(created.id)
      shown = Workflow.find(@live.id)

      assert_queries_count(6) { ActiveRecord::Base.uncached { Workflows::RunOverlay.call(run: run, shown: shown) } }
    end
  end

  private

  def overlay_run(step_runs, reviewer)
    Versions.save!(@live, actor: Versions::Actor.system) { @live.update!(description: "v#{step_runs}") }
    run = create(:workflow_run, :running, workflow: @live, project: @project)
    step_runs.times do |i|
      step_run = create(:step_run, workflow_run: run, step: i.even? ? @fetch : @write, state: "waiting_input",
                                   reviewer_user_ids: [ reviewer.id ], workflow_version: @live.latest_version)
      create(:workflow_run_asset, workflow_run: run, produced_by_step_run: step_run)
    end
    run
  end
end
