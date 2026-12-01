# frozen_string_literal: true

require "test_helper"

# A Condition, its branch edges and a Run a workflow step travel in a v2 package: the body workflow is exported with its
# parent, everything is named by key, and the install rewrites the keys to the ids it created.
class Templates::LogicNodesRoundTripTest < ActiveSupport::TestCase
  include CanvasTemplateHelper
  include PackageHelper

  setup do
    @scenario = WorkflowCanvasScenario.new.build(logic: true)
    @user = @scenario.user
    @source = @scenario.project
    @company = @scenario.company
    canvas = build_canvas_workflow(@scenario)
    @body = canvas.workflow
    @body.update!(name: "Report body")
    @kpis = canvas.kpis
    @parent = create(:workflow, scope: @source, name: "Monthly run")
    @target = create(:project, company: @company, owner: @user)
    resolve_hosts_publicly!
    build_parent
  end

  def build_parent
    Versions.save!(@parent, actor: Versions::Actor.ui(@user)) do
      @gather = @parent.steps.create!(name: "Gather", kind: "agent", position: 1, output_asset_specs: [ { "name" => "client.txt" } ])
      @check = @parent.steps.create!(name: "Is it big", kind: "action", agent: nil, position: 2, depends_on_step_ids: [ @gather.id ],
                                     kind_config: { "target" => "condition", "effect" => "read", "output_name" => "condition.json", "expression" => "a",
                                                    "arguments" => { "a" => "{{output:#{@gather.id}:client.txt}}" } })
      @run = @parent.steps.create!(name: "Run report", kind: "run_workflow", agent: nil, position: 3, depends_on_step_ids: [ @check.id ],
                                   branch_dependencies: { @check.id.to_s => "then" },
                                   kind_config: { "workflow_id" => @body.id, "budget_cents" => 500, "output_name" => "reports",
                                                  "inputs" => { "client" => { "output" => { "step" => @gather.id, "file" => "client.txt" } } },
                                                  "collect" => [ { "step_key" => @kpis.id.to_s, "output_name" => "kpis.txt" } ] })
      @other = @parent.steps.create!(name: "Say no", kind: "agent", position: 4, depends_on_step_ids: [ @check.id ],
                                     branch_dependencies: { @check.id.to_s => "else" })
    end
  end

  def export(workflow_ids: [ @parent.id ], slug: "monthly-run")
    Templates::Exporter.new(project: @source, namespace: @company.slug, slug: slug, name: "Monthly run", include_board: false,
                            public_catalog: false, workflow_ids: workflow_ids).call
  end

  def web_reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))

  def install!(definition = export.package.definition, key: "k1")
    version = record_version(Templates::Package.new(definition: definition), company: @company, publisher: @user)
    Templates::Installer.new(package_version: version, user: @user, target: { project: @target }, idempotency_key: key, reviewer: web_reviewer).apply
  end

  def workflow_steps(result, name) = result.project.workflows.find_by!(name: name).steps.not_deleted.index_by(&:name)

  def entry(definition, workflow_name, step_name)
    workflow = definition["workflows"].find { |candidate| candidate["name"] == workflow_name }
    workflow["steps"].find { |step| step["name"] == step_name }
  end

  def integers_under(value, key = nil, found = [])
    case value
    when Hash then value.each { |inner_key, inner| integers_under(inner, inner_key, found) }
    when Array then value.each { |inner| integers_under(inner, key, found) }
    when Integer then found << key if key.to_s.include?("workflow")
    end
    found
  end

  test "exporting the parent alone adds the body, named by key, with a note" do
    result = export
    definition = result.package.definition

    assert_equal 2, definition["format_version"]
    assert_equal [ "Monthly run", "Report body" ], definition["workflows"].pluck("name")
    assert_includes result.notes, "Report body was added because Monthly run runs it."
    run = entry(definition, "Monthly run", "Run report")
    body_key = definition["workflows"].find { |workflow| workflow["name"] == "Report body" }["key"]
    assert_equal "run_workflow", run["kind"]
    assert_equal body_key, run["kind_config"]["workflow"]
    assert_not run["kind_config"].key?("workflow_id")
    assert_equal({ "client" => { "output" => { "step" => "gather", "file" => "client.txt" } } }, run["kind_config"]["inputs"])
    assert_equal [ { "step_key" => "kpis", "output_name" => "kpis.txt" } ], run["kind_config"]["collect"]
    assert_equal({ "is_it_big" => "then" }, run["branch_dependencies"])
    assert_equal({ "is_it_big" => "else" }, entry(definition, "Monthly run", "Say no")["branch_dependencies"])
    assert_equal "condition", entry(definition, "Monthly run", "Is it big").dig("kind_config", "target")
  end

  test "a body already selected is not announced" do
    assert_empty export(workflow_ids: [ @parent.id, @body.id ]).notes.grep(/was added because/)
  end

  test "the exported package validates" do
    assert_empty Templates::Validator.new(export.package, public_catalog: false).errors
  end

  test "the package carries no workflow id" do
    definition = export.package.definition

    assert_empty integers_under(definition)
    assert_not_includes definition.to_json, @body.id.to_s.then { |id| "\"workflow\":#{id}" }
    entry(definition, "Monthly run", "Run report")["branch_dependencies"].each_key { |key| assert_not_equal @check.id.to_s, key }
  end

  test "the round trip keeps the body and the branch edges by key" do
    result = install!
    parent = workflow_steps(result, "Monthly run")
    body = result.project.workflows.find_by!(name: "Report body")
    run, check, gather, other = parent.values_at("Run report", "Is it big", "Gather", "Say no")

    assert_equal body.id, run.kind_config["workflow_id"]
    assert_not_equal @body.id, run.kind_config["workflow_id"]
    assert_equal({ check.id.to_s => "then" }, run.branch_dependencies)
    assert_equal({ check.id.to_s => "else" }, other.branch_dependencies)
    assert_equal [ check.id ], run.depends_on_step_ids
    assert_equal({ "client" => { "output" => { "step" => gather.id, "file" => "client.txt" } } }, run.kind_config["inputs"])
    installed_kpis = body.steps.not_deleted.find_by!(name: "KPIs")
    assert_equal [ { "step_key" => installed_kpis.id.to_s, "output_name" => "kpis.txt" } ], run.kind_config["collect"]
    assert_equal [ 500, "reports" ], run.kind_config.values_at("budget_cents", "output_name")
    assert_equal "condition", check.kind_config["target"]
    assert_equal "{{output:#{gather.id}:client.txt}}", check.kind_config.dig("arguments", "a")
    assert_equal [ "Monthly run", "Report body" ], result.project.workflows.pluck(:name).sort
  end

  test "the body keeps its own bindings and run inputs" do
    result = install!
    body = result.project.workflows.find_by!(name: "Report body")
    steps = body.steps.not_deleted.index_by(&:name)

    assert_equal @body.config["inputs"], body.config["inputs"]
    assert_equal({ "output" => { "step" => steps["KPIs"].id, "file" => "kpis.txt" }, "creates_dependency" => true },
                 steps["Write the KPI narrative"].port_bindings["metrics"])
  end

  test "the installed parent passes the same checks and installs no active schedule" do
    result = install!
    parent = result.project.workflows.find_by!(name: "Monthly run")

    assert_nothing_raised do
      Workflows::RunWorkflowCheck.verify!(parent)
      Workflows::BranchCheck.verify!(parent)
    end
    assert_empty result.project.workflows.flat_map { |workflow| workflow.trigger_bindings.where(enabled: true).to_a }
  end

  test "a package that lists the parent before its body installs" do
    definition = export.package.definition
    assert_equal [ "Monthly run", "Report body" ], definition["workflows"].pluck("name")

    assert_nothing_raised { install!(definition) }
  end

  # A step name of only spaces passes the schema and is refused by the model, so the install is where it fails.
  test "a failure at save time leaves nothing behind, the body included" do
    definition = export.package.definition
    entry(definition, "Monthly run", "Say no")["name"] = "   "
    assert_empty Templates::Validator.new(Templates::Package.new(definition: definition), public_catalog: false).errors

    assert_no_difference [ -> { Workflow.count }, -> { Step.count } ] do
      assert_raises(ActiveRecord::RecordInvalid) { install!(definition) }
    end
  end

  test "a body that can't be exported refuses the export" do
    @body.steps.not_deleted.first.update_columns(agent_id: create(:agent).id)

    error = assert_raises(Templates::Exporter::ExportError) { export }

    assert_match(/Report body/, error.errors.join)
  end

  test "an archived body refuses the export" do
    @body.update_columns(deleted_at: Time.current)

    error = assert_raises(Templates::Exporter::ExportError) { export }

    assert_includes error.errors, "workflow Monthly run step Run report: its workflow Report body is not available to export"
  end

  test "an input literal that looks project-specific is noted" do
    @run.update!(kind_config: @run.kind_config.merge("inputs" => { "client" => { "literal" => "987654321" } }))

    assert_includes export.notes, "workflows.0.steps.2.kind_config.inputs.client.literal looks project-specific (GA4 property); consider passing it as a run input"
  end

  test "a secret typed in an input literal stops the export" do
    secret = @scenario.add_secret
    @run.update!(kind_config: @run.kind_config.merge("inputs" => { "client" => { "literal" => secret.decrypted_value } }))

    error = assert_raises(Templates::Exporter::ExportError) { export }

    assert(error.errors.any? { |message| message.include?("holds the value of the secret API_TOKEN") })
  end

  test "a secret in the body workflow stops the export of its parent" do
    secret = @scenario.add_secret
    @body.steps.not_deleted.find_by!(name: "GA4").update_columns(instructions: "token #{secret.decrypted_value}")

    error = assert_raises(Templates::Exporter::ExportError) { export }

    assert(error.errors.any? { |message| message.include?("holds the value of the secret #{secret.name}") })
  end

  test "a workflow of another project is never exported as a body" do
    foreign = create(:workflow, scope: create(:project, company: @company, owner: @user), name: "Foreign")
    @run.update_columns(kind_config: @run.kind_config.merge("workflow_id" => foreign.id))

    error = assert_raises(Templates::Exporter::ExportError) { export }

    assert_includes error.errors, "workflow Monthly run step Run report: its workflow is not in this project"
    assert_not_includes error.errors.join, "Foreign"
  end

  test "a parent without a chosen body refuses the export" do
    @run.update_columns(kind_config: @run.kind_config.except("workflow_id"))

    error = assert_raises(Templates::Exporter::ExportError) { export }

    assert_includes error.errors, "workflow Monthly run step Run report: choose the workflow it runs before exporting"
  end

  test "a company without logic nodes refuses the install with a clear message" do
    definition = export.package.definition
    with_feature(:workflow_control_nodes, false, company: @company) do
      error = assert_raises(Templates::Planner::NotAllowed) { install!(definition) }
      assert_equal "This package uses logic nodes (a Condition, a branch or Run a workflow), which are not enabled for this company.", error.message
    end
  end

  test "a Run a workflow step alone makes the package v2, and each step finds its own body" do
    simple = create(:workflow, scope: @source, name: "Simple body")
    create(:step, workflow: simple, name: "Only", position: 1)
    plain = create(:workflow, scope: @source, name: "Plain parent")
    Versions.save!(plain, actor: Versions::Actor.ui(@user)) do
      plain.steps.create!(name: "Run simple", kind: "run_workflow", agent: nil, position: 1, kind_config: { "workflow_id" => simple.id })
      plain.steps.create!(name: "Run report", kind: "run_workflow", agent: nil, position: 2,
                          kind_config: { "workflow_id" => @body.id, "inputs" => { "client" => { "literal" => "Acme" } } })
    end

    definition = export(workflow_ids: [ plain.id ]).package.definition
    result = install!(definition)
    steps = workflow_steps(result, "Plain parent")

    assert_equal 2, definition["format_version"]
    assert_equal [ "Plain parent", "Simple body", "Report body" ], definition["workflows"].pluck("name")
    assert_equal result.project.workflows.find_by!(name: "Simple body").id, steps["Run simple"].kind_config["workflow_id"]
    assert_equal result.project.workflows.find_by!(name: "Report body").id, steps["Run report"].kind_config["workflow_id"]
  end

  test "a package that only a Run a workflow step makes v2 is v2 without any other v2 feature" do
    simple = create(:workflow, scope: @source, name: "Simple body")
    create(:step, workflow: simple, name: "Only", position: 1)
    plain = create(:workflow, scope: @source, name: "Plain parent")
    Versions.save!(plain, actor: Versions::Actor.ui(@user)) do
      plain.steps.create!(name: "Run simple", kind: "run_workflow", agent: nil, position: 1, kind_config: { "workflow_id" => simple.id })
    end

    assert_equal 2, export(workflow_ids: [ plain.id ]).package.definition["format_version"]
  end

  test "a company without action steps is told so, apart from logic nodes" do
    definition = export.package.definition
    with_feature(:workflow_action_steps, false, company: @company) do
      error = assert_raises(Templates::Planner::NotAllowed) { install!(definition) }
      assert_equal "This package uses Run a workflow or a Condition, which need action steps; they are not enabled for this company.", error.message
    end
  end

  test "a Condition alone makes the package v2" do
    plain = create(:workflow, scope: @source, name: "Only a condition")
    Versions.save!(plain, actor: Versions::Actor.ui(@user)) do
      plain.steps.create!(name: "Check", kind: "action", agent: nil, position: 1,
                          kind_config: { "target" => "condition", "effect" => "read", "output_name" => "condition.json", "expression" => "`true`" })
    end

    definition = export(workflow_ids: [ plain.id ]).package.definition

    assert_equal 2, definition["format_version"]
    assert_equal [ "Only a condition" ], definition["workflows"].pluck("name")
  end
end
