# frozen_string_literal: true

require "test_helper"

# A For each step in a package: its list is named by step key (never a database id), the exporter writes that shape, the
# validator and the schema hold it, and the installer turns the keys back into the new project's step ids.
class Templates::ForEachRoundTripTest < ActiveSupport::TestCase
  include CanvasTemplateHelper
  include PackageHelper

  setup do
    @scenario = WorkflowCanvasScenario.new.build(logic: true, schedule: false)
    @user = @scenario.user
    @source = @scenario.project
    @company = @scenario.company
    @target = create(:project, company: @company, owner: @user)
    inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ]
    @body = create(:workflow, scope: @source, name: "Per item", config: { "inputs" => inputs })
    @write = create(:step, workflow: @body, name: "Write", position: 1, output_asset_specs: [ { "name" => "report.md" } ])
    @parent = create(:workflow, scope: @source, name: "Monthly")
    Versions.save!(@parent, actor: Versions::Actor.ui(@user)) do
      @list = @parent.steps.create!(name: "List", kind: "agent", position: 1, output_asset_specs: [ { "name" => "list.json" } ])
      @each = @parent.steps.create!(name: "Each", kind: "run_workflow", agent: nil, position: 2, depends_on_step_ids: [ @list.id ],
                                    kind_config: { "workflow_id" => @body.id, "output_name" => "items",
                                                   "for_each" => { "items" => { "output" => { "step" => @list.id, "file" => "list.json" } },
                                                                   "item_key" => "id", "max_items" => 40, "max_parallel" => 2, "on_item_failure" => "fail_fast" } })
    end
    resolve_hosts_publicly!
  end

  def export = Templates::Exporter.new(project: @source, namespace: @company.slug, slug: "monthly", name: "Monthly", include_board: false, public_catalog: false, workflow_ids: [ @parent.id ]).call

  def web_reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))

  def install!(definition = export.package.definition, key: "k1")
    version = record_version(Templates::Package.new(definition: definition), company: @company, publisher: @user)
    Templates::Installer.new(package_version: version, user: @user, target: { project: @target }, idempotency_key: key, reviewer: web_reviewer).apply
  end

  def entry(definition, workflow_name, step_name)
    definition["workflows"].find { |workflow| workflow["name"] == workflow_name }["steps"].find { |step| step["name"] == step_name }
  end

  def errors_of(definition) = Templates::Validator.new(Templates::Package.new(definition: definition), public_catalog: false).errors

  test "the export names the list by step key and carries every setting" do
    definition = export.package.definition
    run = entry(definition, "Monthly", "Each")

    assert_equal({ "items" => { "output" => { "step" => "list", "file" => "list.json" } }, "item_key" => "id", "max_items" => 40, "max_parallel" => 2, "on_item_failure" => "fail_fast" },
                 run["kind_config"]["for_each"])
    assert_not_includes definition["workflows"].to_json, "\"step\":#{@list.id}"
    assert_empty errors_of(definition)
  end

  test "a context list is exported as it is, and one nothing provides stops the export" do
    @each.update_columns(kind_config: @each.kind_config.merge("for_each" => { "items" => { "context" => "input.rows" } }))
    assert_raises(Templates::Exporter::ExportError) { export }

    @parent.update!(config: { "inputs" => [ { "name" => "rows", "label" => "Rows", "type" => "aixle/record@1", "required" => true } ] })
    @each.update_columns(kind_config: @each.kind_config.merge("for_each" => { "items" => { "context" => "input.rows" }, "max_items" => 25, "max_parallel" => 3, "on_item_failure" => "continue" }))

    assert_equal({ "context" => "input.rows" }, entry(export.package.definition, "Monthly", "Each").dig("kind_config", "for_each", "items"))
  end

  test "a list read from a step outside the workflow stops the export" do
    foreign = create(:step, workflow: create(:workflow, scope: @source, name: "Other"), name: "Foreign", position: 1)
    @each.update_columns(kind_config: @each.kind_config.merge("for_each" => @each.kind_config["for_each"].merge("items" => { "output" => { "step" => foreign.id, "file" => "list.json" } })))

    error = assert_raises(Templates::Exporter::ExportError) { export }

    assert_includes error.errors, "workflow Monthly step Each passes an input from a step outside this workflow"
  end

  test "a secret typed into the item key stops the export" do
    secret = @scenario.add_secret
    @each.update_columns(kind_config: @each.kind_config.merge("for_each" => @each.kind_config["for_each"].merge("item_key" => "`\"#{secret.decrypted_value}\"`")))

    error = assert_raises(Templates::Exporter::ExportError) { export }

    assert(error.errors.any? { |message| message.include?("holds the value of the secret #{secret.name}") })
  end

  test "the schema refuses a step id in the list" do
    definition = export.package.definition
    entry(definition, "Monthly", "Each")["kind_config"]["for_each"]["items"]["output"]["step"] = @list.id

    assert_not_empty errors_of(definition)
  end

  test "the install turns the step key into the new project's step id" do
    result = install!
    parent = result.project.workflows.find_by!(name: "Monthly").steps.not_deleted.index_by(&:name)
    body = result.project.workflows.find_by!(name: "Per item")

    each = parent["Each"]
    assert_equal body.id, each.kind_config["workflow_id"]
    assert_equal({ "items" => { "output" => { "step" => parent["List"].id, "file" => "list.json" } }, "item_key" => "id", "max_items" => 40, "max_parallel" => 2, "on_item_failure" => "fail_fast" },
                 each.kind_config["for_each"])
    assert_not_equal @list.id, each.kind_config.dig("for_each", "items", "output", "step")
    assert_equal "items", each.kind_config["output_name"]
    assert_equal [ "items/items.json" ], each.output_asset_specs.pluck("name")
    assert_nothing_raised { Workflows::RunWorkflowCheck.verify!(each.workflow) }
  end

  test "the install keeps a context list and the defaults" do
    definition = export.package.definition
    entry(definition, "Monthly", "Each")["kind_config"]["for_each"] = { "items" => { "context" => "input.rows" } }
    entry(definition, "Monthly", "Each")["depends_on"] = []
    definition["workflows"].find { |workflow| workflow["name"] == "Monthly" }["run_inputs"] = [ { "name" => "rows", "label" => "Rows", "type" => "aixle/record@1", "required" => true } ]

    each = install!(definition).project.workflows.find_by!(name: "Monthly").steps.not_deleted.find_by!(name: "Each")

    assert_equal({ "items" => { "context" => "input.rows" }, "max_items" => 25, "max_parallel" => 3, "on_item_failure" => "continue" }, each.kind_config["for_each"])
  end

  test "a failure at save time leaves nothing behind" do
    definition = export.package.definition
    entry(definition, "Monthly", "Each")["name"] = "   "

    assert_no_difference [ -> { Workflow.count }, -> { Step.count } ] do
      assert_raises(ActiveRecord::RecordInvalid) { install!(definition) }
    end
  end
end
