# frozen_string_literal: true

require "test_helper"

class ChildRunReconcilerTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project, name: "Tree")
    @step = create(:step, workflow: @workflow, position: 1)
    @root = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
    Rails.logger.stubs(:info)
    Rails.logger.stubs(:warn)
    Rails.logger.stubs(:error)
  end

  def child_of(parent_run, state: "running")
    node = create(:step_run, workflow_run: parent_run, step: @step, state: "running")
    create(:workflow_run, project: @project, workflow: @workflow, user: @user, source: "parent_step", parent_step_run: node,
                          root_run: parent_run.root_run || parent_run, state: state)
  end

  def execution(run, state) = TemporalService.stubs(:execution_state).with(run.execution_workflow_id).returns(state)

  test "a child under a parent whose execution closed is cancelled" do
    child = child_of(@root)
    execution(@root, :closed)

    assert_equal 1, ChildRunReconciler.run

    assert_equal "cancelled", child.reload.state
    assert child.stop_requested_at
  end

  test "a parent Temporal has no execution for counts as closed" do
    child = child_of(@root)
    execution(@root, :not_found)

    ChildRunReconciler.run

    assert_equal "cancelled", child.reload.state
  end

  test "a child under a live parent is untouched" do
    child = child_of(@root)
    execution(@root, :running)

    assert_equal 0, ChildRunReconciler.run

    assert_equal "running", child.reload.state
    assert_nil child.stop_requested_at
  end

  test "a parent that cannot be asked about is alive, and so is a Temporal that is off" do
    child = child_of(@root)
    execution(@root, :unknown)

    assert_equal 0, ChildRunReconciler.run
    assert_equal "running", child.reload.state
  end

  test "a child under a parent run that ended is cancelled whatever Temporal says" do
    %w[completed failed cancelled].each do |state|
      parent = create(:workflow_run, project: @project, workflow: @workflow, user: @user, state: state)
      child = child_of(parent)
      execution(parent, :running)

      ChildRunReconciler.run

      assert_equal "cancelled", child.reload.state, "parent #{state}"
    end
  end

  test "a child under a parent a cancel was requested of heals a lost cancel signal" do
    child = child_of(@root)
    @root.update_columns(stop_requested_at: Time.current)
    execution(@root, :running)

    ChildRunReconciler.run

    assert_equal "cancelled", child.reload.state
  end

  test "a pending, never-started child of an ended parent is cancelled" do
    @root.update_columns(state: "cancelled")
    child = child_of(@root, state: "pending")

    ChildRunReconciler.run

    assert_equal "cancelled", child.reload.state
  end

  test "running it twice changes nothing the second time" do
    child = child_of(@root)
    execution(@root, :closed)
    ChildRunReconciler.run
    stopped_at = child.reload.stop_requested_at

    assert_equal 0, ChildRunReconciler.run

    assert_equal [ "cancelled", stopped_at ], [ child.reload.state, child.stop_requested_at ]
  end

  test "a grandchild chain goes with its parent's parent" do
    child = child_of(@root)
    grandchild = child_of(child)
    execution(@root, :closed)
    TemporalService.stubs(:execution_state).with(child.execution_workflow_id).returns(:running)

    ChildRunReconciler.run

    assert_equal %w[cancelled cancelled], [ child, grandchild ].map { |run| run.reload.state }
  end

  test "a grandchild whose own parent closed under a live root is cancelled alone" do
    child = child_of(@root)
    grandchild = child_of(child)
    execution(@root, :running)
    TemporalService.stubs(:execution_state).with(child.execution_workflow_id).returns(:closed)

    ChildRunReconciler.run

    assert_equal %w[running cancelled], [ child, grandchild ].map { |run| run.reload.state }
  end

  test "the admission reconciler's pass runs it" do
    child = child_of(@root)
    execution(@root, :closed)

    SessionAdmissionReconciler.run

    assert_equal "cancelled", child.reload.state
  end

  test "a hundred live children do not hide an orphan with a higher id" do
    node = create(:step_run, workflow_run: @root, step: @step, state: "running")
    101.times do |index|
      create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user, source: "parent_step", parent_step_run: node,
                                      root_run: @root, item_index: index)
    end
    ended = create(:workflow_run, :completed, project: @project, workflow: @workflow, user: @user)
    orphan = child_of(ended)
    execution(@root, :running)

    assert_equal 1, ChildRunReconciler.run(limit: 100)

    assert_equal "cancelled", orphan.reload.state
    assert_equal 101, @root.step_runs.flat_map(&:child_runs).count { |run| run.state == "running" }
  end

  test "a hundred live children do not hide an orphan whose parent's execution closed" do
    node = create(:step_run, workflow_run: @root, step: @step, state: "running")
    101.times do |index|
      create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user, source: "parent_step", parent_step_run: node,
                                      root_run: @root, item_index: index)
    end
    closed = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
    orphan = child_of(closed)
    execution(@root, :running)
    execution(closed, :closed)

    ChildRunReconciler.run(limit: 100)

    assert_equal "cancelled", orphan.reload.state
  end

  test "Temporal is asked once per live parent, however many children it has" do
    node = create(:step_run, workflow_run: @root, step: @step, state: "running")
    3.times do |index|
      create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user, source: "parent_step", parent_step_run: node,
                                      root_run: @root, item_index: index)
    end
    TemporalService.expects(:execution_state).with(@root.execution_workflow_id).once.returns(:running)

    ChildRunReconciler.run
  end
end
