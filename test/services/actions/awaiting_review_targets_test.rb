# frozen_string_literal: true

require "test_helper"

# A step may be saved against a connector, operation or block that waits for review (C12), so a package's workflow can be
# installed before anyone approves what it brought. Running it is refused until they are approved.
class AwaitingReviewTargetsTest < ActiveSupport::TestCase
  include CompositeHelper

  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    enable_company_feature(:workflow_action_steps, @company)
    @connector = create(:api_connector, :proposed, scope: @project, name: "Ledger")
    @operation = create(:api_operation, :proposed, api_connector: @connector, name: "list_entries",
                                                   input_schema: { "type" => "object", "properties" => { "query" => { "type" => "object" } } })
    @workflow = create(:workflow, scope: @project)
  end

  def rest_config(extra = {})
    { "target" => "rest_operation", "api_operation_id" => @operation.id, "effect" => "read" }.merge(extra)
  end

  def action_step(config)
    @workflow.steps.new(name: "List", position: @workflow.steps.count + 1, kind: "action", kind_config: config)
  end

  def block_manifest(slug = "entries")
    { "kind" => "block", "namespace" => "acme", "slug" => slug, "version" => 1, "label" => "Entries", "executor" => "action",
      "ports" => { "in" => {}, "out" => { "entries" => "aixle/string@1" } },
      "uses" => { "transport" => "rest", "connection" => "Ledger", "operation" => "list_entries" } }
  end

  def proposed_block(**attributes)
    create(:module_definition, :proposed, scope: @project, kind: "block", slug: "entries", manifest: block_manifest, **attributes)
  end

  def flow_issues = DataFlow::Check.for_workflow(@workflow.reload, project: @project).errors.map { |issue| [ issue.code, issue.message ] }

  test "a step saves against an operation that waits for review, and the workflow can't run until it is approved" do
    step = action_step(rest_config)

    assert step.save, step.errors.full_messages.to_sentence
    assert_nil Actions::Catalog.new(@project).resolve(step.kind_config), "run time sees enabled targets only"
    assert_equal [ [ "target_awaiting_review", "Approve Ledger in Connectors → REST APIs before running." ] ], flow_issues
  end

  test "a step saves against a block that waits for review" do
    @connector.update_columns(enabled: true, reviewed_at: Time.current)
    @operation.update_columns(enabled: true, reviewed_at: Time.current)
    proposed_block
    step = action_step(rest_config("block" => "acme/entries@1"))

    assert step.save, step.errors.full_messages.to_sentence
    assert_raises(Modules::Registry::Unknown) { Modules::Registry.new(@project).block("acme/entries@1") }
    entry = Modules::Registry.new(@project, include_awaiting_review: true).block("acme/entries@1")
    assert_equal [ "valid", true ], [ entry.status, entry.awaiting_review ]
    assert_equal [ [ "target_awaiting_review", "Approve block acme/entries@1 in Blocks before running." ] ], flow_issues
  end

  test "a block over an operation that waits for review is awaiting review itself" do
    create(:module_definition, scope: @project, kind: "block", slug: "entries", manifest: block_manifest)

    entry = Modules::Registry.new(@project, include_awaiting_review: true).block("acme/entries@1")

    assert_equal [ "valid", true ], [ entry.status, entry.awaiting_review ]
    assert_equal "invalid", Modules::Registry.new(@project).block("acme/entries@1").status
  end

  test "rejected, archived and revoked rows never count" do
    [ -> { @operation.update_columns(rejected_at: Time.current) },
      -> { @connector.update_columns(archived_at: Time.current) },
      -> { @connector.update_columns(package_revoked_at: Time.current) },
      -> { @operation.update_columns(package_revoked_at: Time.current) } ].each do |change|
      ApplicationRecord.transaction do
        change.call
        step = action_step(rest_config)

        assert_not step.valid?
        raise ActiveRecord::Rollback
      end
    end
  end

  test "a revoked block is not offered while it waits" do
    proposed_block(package_revoked_at: Time.current)

    entry = Modules::Registry.new(@project, include_awaiting_review: true).block("acme/entries@1")

    assert_equal [ "invalid", false ], [ entry.status, entry.awaiting_review ]
    assert_match(/\Awas revoked by its publisher/, entry.reason)
  end

  test "a reviewed operation someone switched off is not awaiting review" do
    @connector.update_columns(enabled: true, reviewed_at: Time.current)
    @operation.update_columns(reviewed_at: Time.current)

    assert_not action_step(rest_config).valid?
  end
end
