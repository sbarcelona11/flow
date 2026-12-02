# frozen_string_literal: true

require "test_helper"

# F6 class: a declared key dropped on a write path. A step that runs another workflow must come out of every path that
# writes steps with its body, its input bindings, its collected outputs and its cap, or the path must refuse it.
class Workflows::RunWorkflowCarryTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @actor = Versions::Actor.ui(@user)
    @project = create(:project, company: @company, owner: @user)
    @other = create(:project, company: @company, owner: @user)
    inputs = [ { "name" => "client", "label" => "Client", "type" => "aixle/string@1", "required" => true } ]
    @body = create(:workflow, scope: @project, name: "Report", config: { "inputs" => inputs })
    @write = create(:step, workflow: @body, name: "Write", position: 1, output_asset_specs: [ { "name" => "report.md" } ])
    @workflow = create(:workflow, scope: @project, name: "Monthly")
    around_flags do
      Versions.save!(@workflow, actor: @actor) do
        @source = @workflow.steps.create!(name: "Source", kind: "agent", output_asset_specs: [ { "name" => "client.txt" } ])
        @run = @workflow.steps.create!(name: "Run report", kind: "run_workflow", depends_on_step_ids: [ @source.id ], kind_config: config)
      end
    end
  end

  def config
    { "workflow_id" => @body.id, "inputs" => { "client" => { "output" => { "step" => @source.id, "file" => "client.txt" } } },
      "collect" => [ { "step_key" => @write.id.to_s, "output_name" => "report.md" } ], "budget_cents" => 500, "output_name" => "reports" }
  end

  def around_flags(&)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company, &) }
  end

  def web_reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))

  def assert_carried(copy, path, workflow_id: @body.id)
    source = copy.steps.not_deleted.find_by!(name: "Source")
    step = copy.steps.not_deleted.find_by!(name: "Run report")
    expected = config.merge("workflow_id" => workflow_id, "inputs" => { "client" => { "output" => { "step" => source.id, "file" => "client.txt" } } })
    assert_equal expected, step.kind_config, path
    assert_equal [ { "name" => "reports/report.md" } ], step.output_asset_specs, path
  end

  test "the snapshot carries the settings" do
    steps = Versions::Snapshot.dump(@workflow)["steps"].index_by { |step| step["id"] }

    assert_equal config, steps[@run.id]["kind_config"]
    assert_equal "run_workflow", steps[@run.id]["kind"]
  end

  test "version restore" do
    v1 = @workflow.latest_version
    around_flags do
      Versions.save!(@workflow, actor: @actor) { @run.update!(kind_config: config.merge("budget_cents" => 900, "collect" => [])) }
      Versions.revert!(@workflow, to: v1, actor: @actor)
    end

    assert_carried(@workflow.reload, "version restore")
    assert_equal @run.id, @workflow.steps.not_deleted.find_by!(name: "Run report").id
  end

  test "duplicate in the same project follows the copied steps" do
    around_flags do
      copy = WorkflowDuplicator.new(@workflow, target_scope: @project, reviewer: web_reviewer).duplicate!
      assert_carried(copy, "duplicate (same project)")
    end
  end

  test "duplicate in another project drops the body and says so" do
    around_flags do
      duplicator = WorkflowDuplicator.new(@workflow, target_scope: @other, reviewer: web_reviewer)
      copy = duplicator.duplicate!
      step = copy.steps.not_deleted.find_by!(name: "Run report")

      assert_not step.kind_config.key?("workflow_id")
      assert_equal config["collect"], step.kind_config["collect"]
      assert_equal "reports", step.kind_config["output_name"]
      assert_equal 500, step.kind_config["budget_cents"]
      assert_includes duplicator.summary[:needs_setup], "Choose the workflow Run report runs."
    end
  end

  test "duplicate in another project keeps the outputs a downstream step reads" do
    around_flags do
      Versions.save!(@workflow, actor: @actor) do
        @workflow.steps.create!(name: "Reader", kind: "action", depends_on_step_ids: [ @run.id ],
                                kind_config: { "target" => "transform", "expression" => "rows",
                                               "arguments" => { "rows" => "{{output:#{@run.id}:reports/report.md}}" } })
      end

      copy = WorkflowDuplicator.new(@workflow, target_scope: @other, reviewer: web_reviewer).duplicate!
      node = copy.steps.not_deleted.find_by!(name: "Run report")
      reader = copy.steps.not_deleted.find_by!(name: "Reader")

      assert_equal [ { "name" => "reports/report.md" } ], node.output_asset_specs
      assert_equal "{{output:#{node.id}:reports/report.md}}", reader.kind_config.dig("arguments", "rows")
    end
  end

  test "aggregate save round trip, with an input bound to a step named by its draft key" do
    around_flags do
      steps = Versions::Snapshot.dump(@workflow)["steps"].map { |step| step.merge("key" => step["id"].to_s) }
      steps << { "key" => "new-1", "name" => "Late source", "output_asset_specs" => [ { "name" => "late.txt" } ] }
      steps << { "key" => "new-2", "name" => "Run again", "kind" => "run_workflow", "depends_on_step_ids" => [ "new-1" ],
                 "kind_config" => { "workflow_id" => @body.id, "inputs" => { "client" => { "output" => { "step" => "new-1", "file" => "late.txt" } } } } }
      Versions.save!(@workflow, actor: @actor) { WorkflowAggregateSave.new(@workflow, { "name" => @workflow.name, "steps" => steps }).validate!.apply! }
    end

    assert_carried(@workflow.reload, "aggregate save")
    late = @workflow.steps.not_deleted.find_by!(name: "Late source")
    again = @workflow.steps.not_deleted.find_by!(name: "Run again")
    assert_equal({ "client" => { "output" => { "step" => late.id, "file" => "late.txt" } } }, again.kind_config["inputs"])
  end

  test "aggregate save refuses an input bound to a step that is not in the payload" do
    steps = [ { "key" => "new-1", "name" => "Run", "kind" => "run_workflow",
                "kind_config" => { "workflow_id" => @body.id, "inputs" => { "client" => { "output" => { "step" => "ghost", "file" => "x" } } } } } ]

    error = assert_raises(WorkflowAggregateSave::Invalid) { WorkflowAggregateSave.new(@workflow, { "steps" => steps }).validate! }
    assert_match(/binds an input to a step that is not in the workflow/, error.message)
  end

  test "draft create and apply" do
    around_flags do
      draft = WorkflowDrafts.open!(@workflow, actor: @actor)
      copied = draft.steps.not_deleted.find_by!(name: "Run report")
      assert_equal @body.id, copied.kind_config["workflow_id"]
      assert_equal draft.steps.not_deleted.find_by!(name: "Source").id, copied.kind_config.dig("inputs", "client", "output", "step")

      Versions.save!(@workflow, actor: @actor) { @source.update!(instructions: "changed on live") }
      WorkflowDrafts.apply!(draft, actor: @actor, overwrite: true)
    end

    assert_carried(@workflow.reload, "draft apply")
    assert_equal @run.id, @workflow.steps.not_deleted.find_by!(name: "Run report").id
  end

  test "the draft diff names the original's step ids" do
    around_flags do
      draft = WorkflowDrafts.open!(@workflow, actor: @actor)
      proposed = WorkflowDrafts.changes(draft)[:draft]["steps"].find { |step| step["name"] == "Run report" }

      assert_equal @source.id, proposed.dig("kind_config", "inputs", "client", "output", "step")
    end
  end

  test "a package export carries the kind by key, with the body" do
    result = Templates::Exporter.new(project: @project, namespace: "acme", slug: "exported", name: "Exported", include_board: false).call
    definition = result.package.definition
    run = definition["workflows"].flat_map { |workflow| workflow["steps"] }.find { |step| step["kind"] == "run_workflow" }

    assert_equal 2, definition["format_version"]
    assert_equal definition["workflows"].find { |workflow| workflow["name"] == "Report" }["key"], run["kind_config"]["workflow"]
    assert_not run["kind_config"].key?("workflow_id")
  end

  test "a package that names the kind is refused by the schema" do
    plain = create(:project, company: @company, owner: @user)
    create(:step, workflow: create(:workflow, scope: plain, name: "Plain"), name: "Only", position: 1)
    definition = Templates::Exporter.new(project: plain, namespace: "acme", slug: "plain", name: "Plain", include_board: false).call.package.definition
    definition["workflows"].first["steps"].first["kind"] = "run_workflow"

    assert_raises(Templates::Validator::InvalidPackage) { Templates::Validator.validate!(Templates::Package.new(definition: definition)) }
  end

  test "save as block refuses it" do
    error = assert_raises(Modules::Composite::Extractor::Invalid) do
      Modules::Composite::Extractor.new(workflow: @workflow, step_ids: [ @run.id ], label: "Runner").manifest
    end

    assert_match(/Run report: Run a workflow steps can't be put in a package or a block yet\./, error.message)
  end

  test "a block manifest can't hold the kind" do
    manifest = Modules::Composite::Extractor.new(workflow: @workflow, step_ids: [ @source.id ], label: "Plain").manifest.manifest
    manifest["graph"]["steps"].first["kind"] = "run_workflow"

    assert_raises(Modules::Manifest::Invalid) { Modules::Manifest.from_hash(manifest) }
  end

  test "a workflow that another one runs can't be archived" do
    error = assert_raises(Versions::InUse) { Versions.archive!(@body, actor: @actor) }

    assert_match(/Monthly → Run report/, error.message)
    assert_nothing_raised { Versions.archive!(@workflow, actor: @actor) }
  end

  test "a step of another project that names the workflow does not count or give out its names" do
    foreign = create(:workflow, scope: @other, name: "SECRET-WORKFLOW")
    around_flags { create(:step, workflow: foreign, name: "SECRET-STEP", kind: "run_workflow", kind_config: { "workflow_id" => @body.id }) }

    assert_equal [ { workflow: "Monthly", step: "Run report" } ], Versions::References.usages(@body)
  end
end
