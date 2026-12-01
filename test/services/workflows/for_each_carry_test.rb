# frozen_string_literal: true

require "test_helper"

# F6 class: a declared key dropped on a write path. A step that repeats a workflow must come out of every path that writes
# steps with its For each settings, the list's step id following the copied step, or the path must refuse it.
class Workflows::ForEachCarryTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @actor = Versions::Actor.ui(@user)
    @project = create(:project, company: @company, owner: @user)
    @other = create(:project, company: @company, owner: @user)
    inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ]
    @body = create(:workflow, scope: @project, name: "Per item", config: { "inputs" => inputs })
    @write = create(:step, workflow: @body, name: "Write", position: 1, output_asset_specs: [ { "name" => "report.md" } ])
    @workflow = create(:workflow, scope: @project, name: "Monthly")
    around_flags do
      Versions.save!(@workflow, actor: @actor) do
        @source = @workflow.steps.create!(name: "Source", kind: "agent", output_asset_specs: [ { "name" => "list.json" } ])
        @run = @workflow.steps.create!(name: "Each", kind: "run_workflow", depends_on_step_ids: [ @source.id ], kind_config: config)
      end
    end
  end

  def for_each(step_id = @source.id)
    { "items" => { "output" => { "step" => step_id, "file" => "list.json" } }, "item_key" => "id", "max_items" => 40, "max_parallel" => 2, "on_item_failure" => "fail_fast" }
  end

  def config
    { "workflow_id" => @body.id, "for_each" => for_each, "budget_cents" => 500, "output_name" => "items" }
  end

  def around_flags(&)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company, &) }
  end

  def web_reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))

  def assert_carried(copy, path, workflow_id: @body.id)
    source = copy.steps.not_deleted.find_by!(name: "Source")
    step = copy.steps.not_deleted.find_by!(name: "Each")
    assert_equal config.merge("workflow_id" => workflow_id, "for_each" => for_each(source.id)), step.kind_config, path
  end

  test "the stored settings are complete" do
    assert_equal config, @run.reload.kind_config
  end

  test "the snapshot carries the settings" do
    steps = Versions::Snapshot.dump(@workflow)["steps"].index_by { |step| step["id"] }

    assert_equal config, steps[@run.id]["kind_config"]
  end

  test "version restore" do
    v1 = @workflow.latest_version
    around_flags do
      Versions.save!(@workflow, actor: @actor) { @run.update!(kind_config: config.merge("for_each" => for_each.merge("max_items" => 5))) }
      Versions.revert!(@workflow, to: v1, actor: @actor)
    end

    assert_carried(@workflow.reload, "version restore")
  end

  test "duplicate in the same project follows the copied steps" do
    around_flags do
      copy = WorkflowDuplicator.new(@workflow, target_scope: @project, reviewer: web_reviewer).duplicate!
      assert_carried(copy, "duplicate (same project)")
    end
  end

  test "duplicate in another project keeps the settings, follows the copied step and drops the body" do
    around_flags do
      duplicator = WorkflowDuplicator.new(@workflow, target_scope: @other, reviewer: web_reviewer)
      copy = duplicator.duplicate!
      step = copy.steps.not_deleted.find_by!(name: "Each")
      source = copy.steps.not_deleted.find_by!(name: "Source")

      assert_not step.kind_config.key?("workflow_id")
      assert_equal for_each(source.id), step.kind_config["for_each"]
      assert_includes duplicator.summary[:needs_setup], "Choose the workflow Each runs."
    end
  end

  test "aggregate save round trip, with the list read from a step named by its draft key" do
    around_flags do
      steps = Versions::Snapshot.dump(@workflow)["steps"].map { |step| step.merge("key" => step["id"].to_s) }
      steps << { "key" => "new-1", "name" => "Late list", "output_asset_specs" => [ { "name" => "late.json" } ] }
      steps << { "key" => "new-2", "name" => "Each late", "kind" => "run_workflow", "depends_on_step_ids" => [ "new-1" ],
                 "kind_config" => { "workflow_id" => @body.id, "for_each" => { "items" => { "output" => { "step" => "new-1", "file" => "late.json" } } } } }
      Versions.save!(@workflow, actor: @actor) { WorkflowAggregateSave.new(@workflow, { "name" => @workflow.name, "steps" => steps }).validate!.apply! }
    end

    assert_carried(@workflow.reload, "aggregate save")
    late = @workflow.steps.not_deleted.find_by!(name: "Late list")
    again = @workflow.steps.not_deleted.find_by!(name: "Each late")
    assert_equal({ "items" => { "output" => { "step" => late.id, "file" => "late.json" } }, "max_items" => 25, "max_parallel" => 3, "on_item_failure" => "continue" },
                 again.kind_config["for_each"])
  end

  test "aggregate save refuses a list read from a step that is not in the payload" do
    steps = [ { "key" => "new-1", "name" => "Each", "kind" => "run_workflow",
                "kind_config" => { "workflow_id" => @body.id, "for_each" => { "items" => { "output" => { "step" => "ghost", "file" => "x.json" } } } } } ]

    error = assert_raises(WorkflowAggregateSave::Invalid) { WorkflowAggregateSave.new(@workflow, { "steps" => steps }).validate! }
    assert_match(/Each repeats over a list from a step that is not in the workflow/, error.message)
  end

  test "draft create and apply" do
    around_flags do
      draft = WorkflowDrafts.open!(@workflow, actor: @actor)
      copied = draft.steps.not_deleted.find_by!(name: "Each")
      assert_equal @body.id, copied.kind_config["workflow_id"]
      assert_equal draft.steps.not_deleted.find_by!(name: "Source").id, copied.kind_config.dig("for_each", "items", "output", "step")

      Versions.save!(@workflow, actor: @actor) { @source.update!(instructions: "changed on live") }
      WorkflowDrafts.apply!(draft, actor: @actor, overwrite: true)
    end

    assert_carried(@workflow.reload, "draft apply")
    assert_equal @run.id, @workflow.steps.not_deleted.find_by!(name: "Each").id
  end

  test "the draft diff names the original's step ids" do
    around_flags do
      draft = WorkflowDrafts.open!(@workflow, actor: @actor)
      proposed = WorkflowDrafts.changes(draft)[:draft]["steps"].find { |step| step["name"] == "Each" }

      assert_equal @source.id, proposed.dig("kind_config", "for_each", "items", "output", "step")
    end
  end

  test "save as block refuses it" do
    error = assert_raises(Modules::Composite::Extractor::Invalid) do
      Modules::Composite::Extractor.new(workflow: @workflow, step_ids: [ @run.id ], label: "Looper").manifest
    end

    assert_match(/Each: Run a workflow steps can't be put in a package or a block yet\./, error.message)
  end
end
