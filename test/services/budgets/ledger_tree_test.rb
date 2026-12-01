# frozen_string_literal: true

require "test_helper"

class Budgets::LedgerTreeTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @step = create(:step, workflow: @workflow, position: 1)
    @root = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
    @node = create(:step_run, workflow_run: @root, step: @step)
    @child = child_of(@node)
    @grandchild = child_of(create(:step_run, workflow_run: @child, step: @step))
  end

  def child_of(parent_step_run)
    create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user, source: "parent_step",
                                    parent_step_run: parent_step_run, root_run: parent_step_run.workflow_run.root_run || parent_step_run.workflow_run)
  end

  def spend(run, cents)
    session = create(:terminal_session, :agent_session, project: @project, user: @user)
    UsageStatistic.create!(terminal_session: session, cost_cents: cents)
    create(:step_run, workflow_run: run, step: create(:step, workflow: @workflow, position: 50 + Step.count), terminal_session: session)
  end

  test "the tree spend counts the run and every run below it, and a sibling tree not at all" do
    spend(@root, 10)
    spend(@child, 20)
    last = spend(@grandchild, 30)
    other = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
    spend(other, 500)

    assert_equal 60, Budgets::Ledger.new(last).tree_spent_cents
    assert_equal 60, Budgets::Ledger.new(last).subtree_spent_cents(@root.id)
    assert_equal 30, Budgets::Ledger.new(last).run_spent_cents
    assert_equal 50, Budgets::Ledger.new(last).subtree_spent_cents(@child.id)
  end

  test "a child is held to the root's cap over the whole tree, with the tree scope" do
    @root.update_columns(budget_cents: 100)
    spend(@root, 60)
    child_step_run = spend(@child, 40)

    verdict = Budgets::Ledger.new(child_step_run).verdict

    assert_equal [ :tree, 100, 100 ], [ verdict.scope, verdict.cap_cents, verdict.spent_cents ]
    assert_equal "Budget exceeded: the run tree spent $1.00 of its $1.00 cap.", verdict.message(:running)
  end

  test "a child below the root's cap is not refused, a grandchild is held to the root too" do
    @root.update_columns(budget_cents: 100)
    spend(@root, 60)

    assert_nil Budgets::Ledger.new(spend(@child, 30)).verdict
    assert_equal :tree, Budgets::Ledger.new(spend(@grandchild, 20)).verdict.scope
  end

  test "a child's own cap is held to its own spend, ahead of the root's" do
    @child.update_columns(budget_cents: 10)
    @root.update_columns(budget_cents: 1_000)
    spend(@root, 500)

    assert_equal :run, Budgets::Ledger.new(spend(@child, 10)).verdict.scope
  end

  test "a root's own run cap counts its children once it has them" do
    @root.update_columns(budget_cents: 100)
    spend(@child, 100)

    verdict = Budgets::Ledger.new(spend(@root, 0)).verdict

    assert_equal [ :run, 100 ], [ verdict.scope, verdict.spent_cents ]
  end

  test "a capped child is held to everything it started, under an uncapped root" do
    @child.update_columns(budget_cents: 50)
    spend(@child, 10)

    verdict = Budgets::Ledger.new(spend(@grandchild, 40)).verdict

    assert_equal [ :tree, 50, 50, @child.id ], [ verdict.scope, verdict.cap_cents, verdict.spent_cents, verdict.run_id ]
    assert_equal [ :run, @child.id ], Budgets::Ledger.new(spend(@child, 0)).verdict.then { |v| [ v.scope, v.run_id ] }
  end

  test "a capped child below its cap holds nobody, and its sibling tree is not counted" do
    @child.update_columns(budget_cents: 50)
    spend(@child, 10)
    other_node = create(:step_run, workflow_run: @root, step: @step)
    other_child = child_of(other_node)
    spend(other_child, 500)

    assert_nil Budgets::Ledger.new(spend(@grandchild, 39)).verdict
    assert_nil Budgets::Ledger.new(spend(@root, 5_000)).verdict
  end

  test "a middle cap tighter than the root's refuses first, the root's still holds above it" do
    @root.update_columns(budget_cents: 1_000)
    @child.update_columns(budget_cents: 50)
    spend(@grandchild, 50)

    verdict = Budgets::Ledger.new(spend(@grandchild, 0)).verdict
    assert_equal [ :tree, 50, @child.id ], [ verdict.scope, verdict.cap_cents, verdict.run_id ]

    @child.update_columns(budget_cents: 5_000)
    spend(@root, 950)
    verdict = Budgets::Ledger.new(spend(@grandchild, 0)).verdict
    assert_equal [ :tree, 1_000, @root.id ], [ verdict.scope, verdict.cap_cents, verdict.run_id ]
  end

  test "an uncapped root holds nobody" do
    spend(@root, 5_000)

    assert_nil Budgets::Ledger.new(spend(@child, 5_000)).verdict
  end

  test "a start is refused when the estimate would pass the root's cap" do
    @root.update_columns(budget_cents: 100)
    spend(@root, 70)

    verdict = Budgets::Ledger.new(spend(@child, 0)).verdict(estimate_cents: 31, starting: true)

    assert_equal [ :tree, 31 ], [ verdict.scope, verdict.estimate_cents ]
  end
end
