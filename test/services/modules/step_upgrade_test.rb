# frozen_string_literal: true

require "test_helper"

# Moving chosen steps to a newer version of their block, as one workflow version, or not at all (C13).
class Modules::StepUpgradeTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    enable_company_feature(:workflow_action_steps, @company)
    @connector = create(:api_connector, scope: @project, name: "Px")
    schema = { "type" => "object", "properties" => { "query" => { "type" => "object" } } }
    @list = create(:api_operation, api_connector: @connector, name: "list_items", input_schema: schema)
    @send = create(:api_operation, api_connector: @connector, name: "post_items", http_method: "POST", path: "/items", effect: "send",
                                   input_schema: schema)
    block(1)
    @workflow = create(:workflow, scope: @project, name: "Weekly")
    @step = @workflow.steps.create!(name: "List", position: 1, kind: "action",
                                    kind_config: { "target" => "rest_operation", "api_operation_id" => @list.id, "effect" => "read",
                                                   "block" => "acme/items@1", "output_name" => "items.json",
                                                   "arguments" => { "query" => { "limit" => 5 } } })
    Versions.ensure_baseline!(@workflow)
  end

  def block(version, operation: "list_items", out: "items", config: { "type" => "object", "properties" => { "query" => { "type" => "object" } } })
    manifest = { "kind" => "block", "format_version" => 1, "namespace" => "acme", "slug" => "items", "version" => version, "label" => "Items",
                 "executor" => "action", "ports" => { "in" => {}, "out" => { out => "aixle/string@1" } }, "config" => config,
                 "uses" => { "transport" => "rest", "connection" => "Px", "operation" => operation } }.compact
    create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: "items", version: version, manifest: manifest)
  end

  def upgrade(to_ref, step_ids: [ @step.id ], base_version: @workflow.reload.current_version_number)
    Modules::StepUpgrade.new(workflow: @workflow, step_ids: step_ids, to_ref: to_ref, actor: Versions::Actor.ui(@user), base_version: base_version).call
  end

  test "an action step moves to a compatible version as one new workflow version" do
    block(2)
    before = @workflow.reload.current_version_number

    result = upgrade("acme/items@2")

    assert result.ok?, result.refusals.join("; ")
    assert_equal before + 1, @workflow.reload.current_version_number
    assert_equal [ "acme/items@2", @list.id, "items.json" ], @step.reload.kind_config.values_at("block", "api_operation_id", "output_name")
  end

  test "a version that drops a setting the step uses is refused with the reason, and nothing is saved" do
    block(2, config: { "type" => "object", "properties" => {} })
    before = @workflow.reload.current_version_number

    result = upgrade("acme/items@2")

    assert_not result.ok?
    assert_match(/query is not one of its settings/, result.refusals.join)
    assert_equal [ before, "acme/items@1" ], [ @workflow.reload.current_version_number, @step.reload.kind_config["block"] ]
  end

  test "a version on another operation re-points the step, takes the block's output name and effect, and Governance refuses it unguarded" do
    block(2, operation: "post_items", out: "posted")

    result = upgrade("acme/items@2")

    assert_not result.ok?
    assert_match(/must run after an approval step/, result.refusals.join)
    assert_equal @list.id, @step.reload.kind_config["api_operation_id"]

    approval = @workflow.steps.create!(name: "Approve", position: 2, kind: "approval", kind_config: { "timeout_seconds" => 3600, "on_timeout" => "fail" })
    Versions.save!(@workflow, actor: Versions::Actor.ui(@user)) { @step.update!(depends_on_step_ids: [ approval.id ]) }
    assert upgrade("acme/items@2").ok?
    assert_equal [ @send.id, "send", "posted.json" ], @step.reload.kind_config.values_at("api_operation_id", "effect", "output_name")
  end

  test "a stale base version raises, and steps of another block or workflow are refused" do
    block(2)

    assert_raises(Versions::StaleVersion) { upgrade("acme/items@2", base_version: @workflow.reload.current_version_number - 1) }

    other = create(:workflow, scope: @project).steps.create!(name: "Other", position: 1, kind: "action",
                                                              kind_config: { "target" => "rest_operation", "api_operation_id" => @list.id, "effect" => "read" })
    assert_equal [ "Choose steps of this workflow" ], upgrade("acme/items@2", step_ids: [ other.id ]).refusals
    assert_equal [ "acme/missing@2 is not an enabled block of this project" ], upgrade("acme/missing@2").refusals
  end

  test "a version over an operation that gained an image moves the step's output name to <port>.png" do
    image = create(:api_operation, api_connector: @connector, name: "make_items", http_method: "POST", path: "/make", effect: "write",
                                   input_schema: { "type" => "object", "properties" => { "query" => { "type" => "object" } } },
                                   response_files: [ { "data_path" => "a.*.b", "content_types" => %w[image/png] } ])
    block(2, operation: "make_items")
    approval = @workflow.steps.create!(name: "Approve", position: 2, kind: "approval", kind_config: { "timeout_seconds" => 3600, "on_timeout" => "fail" })
    Versions.save!(@workflow, actor: Versions::Actor.ui(@user)) { @step.update!(depends_on_step_ids: [ approval.id ]) }

    result = upgrade("acme/items@2")

    assert result.ok?, result.refusals.join("; ")
    assert_equal [ image.id, "items.png" ], @step.reload.kind_config.values_at("api_operation_id", "output_name")
  end
end
