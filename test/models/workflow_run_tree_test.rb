# frozen_string_literal: true

require "test_helper"

class WorkflowRunTreeTest < ActiveSupport::TestCase
  setup do
    @root = create(:workflow_run)
    @project = @root.project
    @user = @root.user
    @node = create(:step_run, workflow_run: @root, step: create(:step, workflow: @root.workflow))
  end

  def child_of(parent_run, step_run, **attrs)
    create(:workflow_run, project: @project, user: @user, workflow: create(:workflow, scope: @project),
                          parent_step_run: step_run, root_run_id: parent_run.root_id, source: "parent_step", **attrs)
  end

  test "root_id is itself for a top-level run" do
    assert_equal @root.id, @root.root_id
    assert_not_predicate @root, :child?
    assert_includes WorkflowRun.top_level, @root
  end

  test "a child run points at its parent step run and the root" do
    child = child_of(@root, @node)

    assert_predicate child, :child?
    assert_equal @root.id, child.root_id
    assert_equal @node, child.parent_step_run
    assert_equal @root, child.root_run
    assert_equal [ child ], @node.child_runs.to_a
    assert_equal "parent_step", child.source
    assert_not_includes WorkflowRun.top_level, child
  end

  test "tree_run_ids holds the root and every descendant" do
    child = child_of(@root, @node)
    inner_node = create(:step_run, workflow_run: child, step: create(:step, workflow: child.workflow))
    grandchild = child_of(child, inner_node)
    stranger = create(:workflow_run, project: @project, user: @user)

    expected = [ @root.id, child.id, grandchild.id ].sort
    assert_equal expected, @root.tree_run_ids.pluck(:id).sort
    assert_equal expected, child.tree_run_ids.pluck(:id).sort
    assert_equal expected, grandchild.tree_run_ids.pluck(:id).sort
    assert_not_includes @root.tree_run_ids.pluck(:id), stranger.id
  end

  test "the same item index is taken once per parent step run" do
    child_of(@root, @node, item_index: 0, item_key: "a")

    assert_raises(ActiveRecord::RecordNotUnique) { child_of(@root, @node, item_index: 0, item_key: "b") }
    assert_nothing_raised { child_of(@root, @node, item_index: 1, item_key: "b") }
  end

  test "deleting the parent step run keeps the child run" do
    child = child_of(@root, @node)

    @node.destroy!

    assert_nil child.reload.parent_step_run_id
  end
end
