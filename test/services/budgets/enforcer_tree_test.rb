# frozen_string_literal: true

require "test_helper"

class Budgets::EnforcerTreeTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @root = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user, budget_cents: 100)
    @root_session = live_session(@root, 40)
    @child = child_of(@root_session.step_run)
    @child_session = live_session(@child, 30)
    @grandchild = child_of(@child_session.step_run)
    @grandchild_session = live_session(@grandchild, 30)
    Rails.logger.stubs(:info)
  end

  def child_of(parent_step_run)
    create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user, source: "parent_step",
                                    parent_step_run: parent_step_run, root_run: @root)
  end

  def live_session(run, spent)
    step = create(:step, workflow: @workflow, position: 10 + Step.count)
    session = create(:terminal_session, user: @user, project: @project, session_type: "workflow_step",
                                        state: "ready", container_id: "ctr-#{step.id}", started_at: 1.hour.ago)
    UsageStatistic.create!(terminal_session: session, cost_cents: spent)
    create(:step_run, workflow_run: run, step: step, terminal_session: session)
    session
  end

  test "crossing the root cap stops every open run of the tree" do
    assert_equal :stopped, Budgets::Enforcer.enforce(@grandchild_session)

    assert_equal %w[failed failed failed], [ @root_session, @child_session, @grandchild_session ].map { |s| s.reload.state }
    assert_equal [ "budget_exceeded" ] * 3, [ @root, @child, @grandchild ].map { |r| r.reload.failure_reason }
    assert_equal "tree", @child_session.reload.metadata.fetch(TerminalSession::BUDGET_STOP_KEY)["scope"]
  end

  test "the root's own cap, crossed by a child's spend, stops the children too" do
    assert_equal :stopped, Budgets::Enforcer.enforce(@root_session)

    assert_equal %w[failed failed failed], [ @root_session, @child_session, @grandchild_session ].map { |s| s.reload.state }
  end

  test "below the root cap nothing is stopped" do
    @root.update_columns(budget_cents: 101)

    assert_equal :within, Budgets::Enforcer.enforce(@grandchild_session)
    assert_equal %w[ready ready ready], [ @root_session, @child_session, @grandchild_session ].map { |s| s.reload.state }
  end

  test "a child's own cap stops that child and what it started, not the root" do
    @root.update_columns(budget_cents: nil)
    @child.update_columns(budget_cents: 30)

    assert_equal :stopped, Budgets::Enforcer.enforce(@child_session)
    assert_equal %w[ready failed failed], [ @root_session, @child_session, @grandchild_session ].map { |s| s.reload.state }
  end

  test "a child session under a capped root with no cap of its own is enforced" do
    assert_not_equal :no_cap, Budgets::Enforcer.enforce(@child_session)
  end

  test "Watch enqueues the enforcer when the tree reaches the root's cap" do
    assert_enqueued_with(job: Budgets::EnforceJob) { Budgets::Watch.recorded(@grandchild_session, 1) }
  end

  test "Watch stays quiet below the root's cap" do
    @root.update_columns(budget_cents: 101)

    assert_no_enqueued_jobs(only: Budgets::EnforceJob) { Budgets::Watch.recorded(@grandchild_session, 1) }
  end

  def sessionless_node(run) = create(:step_run, workflow_run: run, step: create(:step, workflow: @workflow, position: 10 + Step.count), state: "running")

  def sessionless_tree(root_cap:, child_cap: nil)
    root = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user, budget_cents: root_cap)
    child = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user, source: "parent_step",
                                            parent_step_run: sessionless_node(root), root_run: root, budget_cents: child_cap)
    grandchild = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user, source: "parent_step",
                                                 parent_step_run: sessionless_node(child), root_run: root)
    [ root, child, grandchild, live_session(grandchild, 100) ]
  end

  test "a root waiting on its session-less node is marked when a grandchild crosses the cap" do
    root, child, grandchild, session = sessionless_tree(root_cap: 100)

    assert_equal :stopped, Budgets::Enforcer.enforce(session)

    assert_equal "failed", session.reload.state
    assert_equal [ "budget_exceeded" ] * 3, [ root, child, grandchild ].map { |run| run.reload.failure_reason }
  end

  test "a capped child is stopped over everything it started, with an uncapped root, and the root is left alone" do
    root, child, grandchild, session = sessionless_tree(root_cap: nil, child_cap: 100)

    assert_equal :stopped, Budgets::Enforcer.enforce(session)

    assert_equal "failed", session.reload.state
    assert_equal [ nil, "budget_exceeded", "budget_exceeded" ], [ root, child, grandchild ].map { |run| run.reload.failure_reason }
  end

  test "a tighter middle cap stops the middle's subtree only" do
    root, child, grandchild, session = sessionless_tree(root_cap: 10_000, child_cap: 100)
    root_session = live_session(root, 1)

    assert_equal :stopped, Budgets::Enforcer.enforce(session)

    assert_equal %w[ready failed], [ root_session, session ].map { |s| s.reload.state }
    assert_equal [ nil, "budget_exceeded", "budget_exceeded" ], [ root, child, grandchild ].map { |run| run.reload.failure_reason }
  end

  test "a run of the tree that already ended is not marked" do
    root, child, _grandchild, session = sessionless_tree(root_cap: 100)
    child.update_columns(state: "completed")

    Budgets::Enforcer.enforce(session)

    assert_nil child.reload.failure_reason
    assert_equal "budget_exceeded", root.reload.failure_reason
  end

  test "the runs of the tree are marked one at a time, lowest id first" do
    _root, _child, _grandchild, session = sessionless_tree(root_cap: 100)
    updates = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      updates << payload if payload[:sql].start_with?('UPDATE "workflow_runs" SET "failure_reason"')
    end

    Budgets::Enforcer.enforce(session)
    ActiveSupport::Notifications.unsubscribe(subscriber)

    assert_empty updates.select { |update| update[:sql].include?("WITH RECURSIVE") }, "one statement over the whole subtree locks its rows in no set order"
    ids = updates.filter_map { |update| update[:sql].include?('"workflow_runs"."id" = $2') ? update[:type_casted_binds][1] : nil }
    assert_operator ids.size, :>=, 2
    assert_equal ids.drop(1).sort, ids.drop(1)
  end

  test "Watch enqueues the enforcer when a child's own cap is crossed by what it started" do
    _root, _child, _grandchild, session = sessionless_tree(root_cap: nil, child_cap: 100)

    assert_enqueued_with(job: Budgets::EnforceJob) { Budgets::Watch.recorded(session, 1) }
  end
end
