# frozen_string_literal: true

require "test_helper"

# F6 class: a declared key dropped on a write path. A workflow C (condition) with A on its then branch and B on its
# else branch must come out of every path that writes steps with both edges intact.
class Workflows::BranchPathsCarryTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @actor = Versions::Actor.ui(@user)
    @project = create(:project, company: @company, owner: @user)
    @other = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project, name: "Branching")
    around_flags do
      Versions.save!(@workflow, actor: @actor) do
        @c = @workflow.steps.create!(name: "C", kind: "action", agent: nil,
                                     kind_config: { "target" => "condition", "expression" => "a", "arguments" => { "a" => "{{context:a}}" } })
        @a = @workflow.steps.create!(name: "A", kind: "agent", depends_on_step_ids: [ @c.id ], branch_dependencies: { @c.id.to_s => "then" })
        @b = @workflow.steps.create!(name: "B", kind: "agent", depends_on_step_ids: [ @c.id ], branch_dependencies: { @c.id.to_s => "else" })
      end
    end
  end

  def around_flags(&)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company, &) }
  end

  def web_reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))

  def assert_edges(copy, path)
    a, b, c = %w[A B C].map { |name| copy.steps.not_deleted.find_by!(name: name) }
    assert_equal({ c.id.to_s => "then" }, a.branch_dependencies, path)
    assert_equal({ c.id.to_s => "else" }, b.branch_dependencies, path)
    assert_nil c.branch_dependencies, path
  end

  test "the snapshot carries branch edges and omits an unset one" do
    steps = Versions::Snapshot.dump(@workflow)["steps"].index_by { |step| step["id"] }

    assert_equal({ @c.id.to_s => "then" }, steps[@a.id]["branch_dependencies"])
    assert_not steps[@c.id].key?("branch_dependencies")
  end

  test "version restore" do
    v1 = @workflow.latest_version
    around_flags do
      Versions.save!(@workflow, actor: @actor) { @a.update!(depends_on_step_ids: [], branch_dependencies: nil) }
      assert_nil @a.reload.branch_dependencies

      Versions.revert!(@workflow, to: v1, actor: @actor)
    end

    assert_edges(@workflow.reload, "version restore")
    assert_equal @a.id, @workflow.steps.not_deleted.find_by!(name: "A").id
  end

  test "version restore of a snapshot from before the column clears the edges" do
    v1 = @workflow.latest_version
    old = v1.snapshot.merge("steps" => v1.snapshot["steps"].map { |step| step.except("branch_dependencies") })
    EntityVersion.where(id: v1.id).update_all(snapshot: old)

    around_flags { Versions.revert!(@workflow, to: v1.reload, actor: @actor) }

    assert_nil @a.reload.branch_dependencies
    assert_equal [ @c.id ], @a.depends_on_step_ids
  end

  test "duplicate in the same project and in another" do
    around_flags do
      same = WorkflowDuplicator.new(@workflow, target_scope: @project, reviewer: web_reviewer).duplicate!
      assert_edges(same, "duplicate (same project)")

      other = WorkflowDuplicator.new(@workflow, target_scope: @other, reviewer: web_reviewer).duplicate!
      assert_edges(other, "duplicate (other project)")
    end
  end

  test "aggregate save round trip, with a new step named by its draft key" do
    around_flags do
      steps = Versions::Snapshot.dump(@workflow)["steps"].map { |step| step.merge("key" => step["id"].to_s) }
      steps << { "key" => "new-1", "name" => "D", "depends_on_step_ids" => [ @c.id.to_s ], "branch_dependencies" => { @c.id.to_s => "else" } }
      Versions.save!(@workflow, actor: @actor) { WorkflowAggregateSave.new(@workflow, { "name" => @workflow.name, "steps" => steps }).validate!.apply! }
    end

    assert_edges(@workflow.reload, "aggregate save")
    assert_equal({ @c.id.to_s => "else" }, @workflow.steps.not_deleted.find_by!(name: "D").branch_dependencies)
  end

  test "aggregate save names a new condition by its draft key" do
    around_flags do
      steps = [
        { "key" => "new-1", "name" => "Cond", "kind" => "action",
          "kind_config" => { "target" => "condition", "expression" => "a", "arguments" => { "a" => "{{context:a}}" } } },
        { "key" => "new-2", "name" => "After", "depends_on_step_ids" => [ "new-1" ], "branch_dependencies" => { "new-1" => "then" } }
      ]
      Versions.save!(@workflow, actor: @actor) { WorkflowAggregateSave.new(@workflow, { "name" => @workflow.name, "steps" => steps }).validate!.apply! }
    end

    cond = @workflow.steps.not_deleted.find_by!(name: "Cond")
    assert_equal({ cond.id.to_s => "then" }, @workflow.steps.not_deleted.find_by!(name: "After").branch_dependencies)
  end

  test "aggregate save refuses a branch edge from a step that is not in the payload" do
    steps = [ { "key" => "new-1", "name" => "After", "branch_dependencies" => { "99999" => "then" } } ]

    error = assert_raises(WorkflowAggregateSave::Invalid) { WorkflowAggregateSave.new(@workflow, { "steps" => steps }).validate! }
    assert_match(/branch edge from a step that is not in the workflow/, error.message)
  end

  test "draft create and apply" do
    around_flags do
      draft = WorkflowDrafts.open!(@workflow, actor: @actor)
      assert_edges(draft, "draft create")

      Versions.save!(@workflow, actor: @actor) { @a.update!(instructions: "changed on live") }
      WorkflowDrafts.apply!(draft, actor: @actor, overwrite: true)
    end

    assert_edges(@workflow.reload, "draft apply")
    assert_equal @a.id, @workflow.steps.not_deleted.find_by!(name: "A").id
  end

  test "draft diff translates the edges into the original's step ids" do
    around_flags do
      draft = WorkflowDrafts.open!(@workflow, actor: @actor)
      proposed = WorkflowDrafts.changes(draft)[:draft]["steps"].find { |step| step["name"] == "A" }

      assert_equal({ @c.id.to_s => "then" }, proposed["branch_dependencies"])
    end
  end

  test "a step by step update keeps the edges when only the name changes" do
    around_flags do
      Versions.save!(@workflow, actor: @actor) { @a.update!(name: "A renamed") }
    end

    assert_equal({ @c.id.to_s => "then" }, @a.reload.branch_dependencies)
  end

  test "a Condition is the only source of an edge, also through the sync" do
    plain = create(:step, workflow: @workflow, name: "Plain", position: 9)
    around_flags do
      steps = Versions::Snapshot.dump(@workflow)["steps"].map { |step| step.merge("key" => step["id"].to_s) }
      steps << { "key" => "new-1", "name" => "Bad", "depends_on_step_ids" => [ plain.id.to_s ], "branch_dependencies" => { plain.id.to_s => "then" } }

      assert_raises(ActiveRecord::RecordInvalid) do
        Versions.save!(@workflow, actor: @actor) { WorkflowAggregateSave.new(@workflow, { "name" => @workflow.name, "steps" => steps }).validate!.apply! }
      end
    end
  end
end
