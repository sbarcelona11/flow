# frozen_string_literal: true

require "test_helper"

class Workflows::ChildRunsTest < ActiveSupport::TestCase
  ChildRuns = Workflows::ChildRuns

  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    create(:agent_credential, user: @user, company: @company)
    inputs = [ { "name" => "client", "label" => "Client", "type" => "aixle/string@1", "required" => true } ]
    @body = create(:workflow, scope: @project, name: "Report", config: { "inputs" => inputs })
    @write = create(:step, workflow: @body, name: "Write", position: 1, output_asset_specs: [ { "name" => "report.md" } ])
    @parent = create(:workflow, scope: @project, name: "Parent")
    @node = enabled do
      create(:step, workflow: @parent, name: "Run report", position: 1, kind: "run_workflow", agent: nil,
                    kind_config: node_config)
    end
    @run = WorkflowService.enqueue(workflow: @parent, project: @project, user: @user, source: :web)
    assert @run.persisted?, @run.errors.full_messages.to_sentence
    @run.update_columns(shared_context: @run.shared_context.merge("period" => { "week_start" => "2026-11-23" }, "fired_at" => "2026-11-30T09:00:00Z"))
    @node_run = @run.step_runs.find_by!(step_id: @node.id)
  end

  def node_config(**more)
    { "workflow_id" => @body.id, "output_name" => "run", "inputs" => { "client" => { "literal" => "Acme" } },
      "collect" => [ { "step_key" => @write.id.to_s, "output_name" => "report.md" } ] }.merge(more.stringify_keys)
  end

  def enabled(action: true, logic: true, &)
    with_feature(:workflow_action_steps, action, company: @company) { with_feature(:workflow_control_nodes, logic, company: @company, &) }
  end

  def start(step_run = @node_run) = enabled { ChildRuns.start(step_run) }

  def finish_child(state: "completed", file: "# Report")
    child = @node_run.child_runs.sole
    write_run = create(:step_run, workflow_run: child, step: @write, state: "completed")
    if file
      child.workflow_run_assets.create!(name: "report.md", produced_by_step_run: write_run, content_type: "text/markdown", file_size: file.bytesize,
                                        s3_key: "workflow_runs/#{child.id}/steps/#{write_run.id}/report.md", file: StringIO.new(file))
    end
    child.update_columns(state: state)
    child
  end

  test "a child run is the parent's, hidden from the relay, with mapped inputs and the parent's period" do
    result = start

    child = @node_run.child_runs.sole
    assert_equal [ @run.project_id, @run.user_id, @run.team_id, "parent_step", nil, "dispatched", @run.id ],
                 child.values_at(:project_id, :user_id, :team_id, :source, :board_task_id, :relay_state, :root_run_id)
    assert_equal "Acme", child.shared_context.dig("input", "client")
    assert_equal @run.shared_context["period"], child.shared_context["period"]
    assert_equal @run.shared_context["fired_at"], child.shared_context["fired_at"]
    assert_equal [ 0, @run.mode ], [ child.item_index, child.mode ]
    assert_equal({ "outcome" => nil, "max_parallel" => 1, "items" => [ { "index" => 0, "child_run_id" => child.id, "state" => "to_start" } ] }, result)
    assert_equal "running", @node_run.reload.state
    assert_not_includes WorkflowRun.stuck_for_relay(1.day.from_now), child
  end

  test "the node's budget and a context binding reach the child" do
    @node.update_columns(budget_cents: nil, kind_config: node_config(budget_cents: 250, inputs: { "client" => { "context" => "period.week_start" } }))
    start

    child = @node_run.child_runs.sole
    assert_equal 250, child.budget_cents
    assert_equal "2026-11-23", child.shared_context.dig("input", "client")
  end

  test "an output binding reads the file of a finished step" do
    producer = create(:step, workflow: @parent, name: "Draft", position: 2, output_asset_specs: [ { "name" => "who.txt" } ])
    producer_run = create(:step_run, workflow_run: @run, step: producer, state: "completed")
    @run.workflow_run_assets.create!(name: "who.txt", produced_by_step_run: producer_run, content_type: "text/plain", file_size: 4,
                                     s3_key: "workflow_runs/#{@run.id}/steps/#{producer_run.id}/who.txt", file: StringIO.new("Zeta"))
    @node.update_columns(kind_config: node_config(inputs: { "client" => { "output" => { "step" => producer.id, "file" => "who.txt" } } }))
    start

    assert_equal "Zeta", @node_run.child_runs.sole.shared_context.dig("input", "client")
  end

  test "an output binding to a file that was never written refuses the item and names the input, not a value" do
    @node.update_columns(kind_config: node_config(inputs: { "client" => { "output" => { "step" => @node.id, "file" => "who.txt" } } }))

    result = start

    assert_equal "refused", result.dig("items", 0, "state")
    assert_match(/\Aclient: the file who.txt is not available/, @node_run.reload.error_message)
    assert_equal 0, @node_run.child_runs.count
  end

  test "a binding that is not an object, or names no context key, refuses the item instead of raising" do
    [ "client", { "context" => nil }, { "context" => 5 }, {} ].each do |binding|
      @node.update_columns(kind_config: node_config(inputs: { "client" => binding }))
      @node_run.update_columns(error_message: nil)

      result = start

      assert_equal "refused", result.dig("items", 0, "state"), binding.inspect
      assert_equal "client: no value is set", @node_run.reload.error_message
    end
  end

  test "a start re-delivered after the node failed or was skipped stays failed and starts nothing" do
    config = @node.kind_config
    @node.update_columns(kind_config: config.except("workflow_id"))
    assert_equal "failed", start["outcome"]
    @node.update_columns(kind_config: config)

    assert_no_difference("WorkflowRun.count") { assert_equal({ "outcome" => "failed", "max_parallel" => 1, "items" => [] }, start) }
  end

  test "a start for a node that was cancelled enqueues nothing and reports it cancelled" do
    @node_run.update_columns(state: "cancelled")

    assert_no_difference("WorkflowRun.count") do
      assert_equal({ "outcome" => "cancelled", "max_parallel" => 1, "items" => [] }, start)
    end
  end

  test "a start for a run that was asked to stop enqueues nothing and ends the node cancelled" do
    @run.update_columns(stop_requested_at: Time.current)

    assert_no_difference("WorkflowRun.count") do
      assert_equal({ "outcome" => "cancelled", "max_parallel" => 1, "items" => [] }, start)
    end
    assert_equal "cancelled", @node_run.reload.state
  end

  test "a re-delivered start creates nothing twice" do
    first = start

    assert_no_difference("WorkflowRun.count") { assert_equal first, start }
  end

  test "a child that has started is reused, not created again" do
    start
    @node_run.child_runs.sole.update_columns(state: "running")

    assert_no_difference("WorkflowRun.count") { assert_equal "reused", start.dig("items", 0, "state") }
  end

  test "a body that no longer passes governance is refused at start" do
    send_step = enabled { create(:step, workflow: @body, name: "Send", position: 2, kind: "action", agent: nil,
                              kind_config: { "target" => "transform", "expression" => "`true`", "output_format" => "json", "output_name" => "t.json", "arguments" => {}, "effect" => "irreversible" }) }
    send_step.update_columns(kind_config: send_step.kind_config.merge("effect" => "send"))

    result = start

    assert_equal "failed", result["outcome"]
    assert_equal [], result["items"]
    assert_equal "failed", @node_run.reload.state
    assert_match(/send action must run after an approval/i, @node_run.error_message)
    assert_equal 0, WorkflowRun.where(parent_step_run_id: @node_run.id).count
  end

  test "a starter who may not run the body is refused" do
    CompanyMembership.where(user: @user, company: @company).update_all(role: "viewer")

    result = start

    assert_equal "failed", result["outcome"]
    assert_equal "You can't run Report, so this step can't start it.", @node_run.reload.error_message
    assert_equal 0, @node_run.child_runs.count
  end

  test "a body that was archived since is refused" do
    @body.update_columns(deleted_at: Time.current)

    assert_equal "failed", start["outcome"]
    assert_includes @node_run.reload.error_message, "The workflow to run must be an active workflow"
  end

  test "a step with no workflow chosen is refused" do
    @node.update_columns(kind_config: node_config.except("workflow_id"))

    assert_equal "failed", start["outcome"]
    assert_equal ChildRuns::UNSET, @node_run.reload.error_message
  end

  test "the flags gate the start" do
    result = enabled(logic: false) { ChildRuns.start(@node_run) }

    assert_equal "failed", result["outcome"]
    assert_equal ChildRuns::DISABLED, @node_run.reload.error_message
  end

  test "a run_workflow node on a dead branch starts no child" do
    parent = create(:workflow, scope: @project, name: "Branching")
    condition = enabled { create(:step, workflow: parent, name: "Is on", position: 1, kind: "action", agent: nil, kind_config: { "target" => "condition", "expression" => "a", "arguments" => { "a" => "{{context:a}}" } }) }
    node = enabled do
      create(:step, workflow: parent, name: "Run report", position: 2, kind: "run_workflow", agent: nil, kind_config: node_config,
                    depends_on_step_ids: [ condition.id ], branch_dependencies: { condition.id.to_s => "then" })
    end
    run = WorkflowService.enqueue(workflow: parent, project: @project, user: @user, source: :web)
    run.step_runs.find_by!(step_id: condition.id).update_columns(state: "completed", branch_verdict: "else")
    node_run = run.step_runs.find_by!(step_id: node.id)

    assert_no_difference("WorkflowRun.count") do
      assert_equal({ "outcome" => "skipped", "max_parallel" => 1, "items" => [] }, start(node_run))
    end
    assert_equal "skipped", node_run.reload.state
  end

  test "an enqueue refusal fails the item, not the execution" do
    @node.update_columns(kind_config: node_config(inputs: {}))

    result = start

    child = nil
    assert_equal({ "outcome" => nil, "max_parallel" => 1, "items" => [ { "index" => 0, "child_run_id" => child, "state" => "refused" } ] }, result)
    assert_match(/Client: is required/, @node_run.reload.error_message)
    assert_equal "running", @node_run.state
    assert_equal 0, @node_run.child_runs.count
  end

  test "finish of a refused item fails the node with the refusal" do
    @node.update_columns(kind_config: node_config(inputs: {}))
    start

    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run))
    assert_match(/\AReport ended refused: .*Client: is required/, @node_run.reload.error_message)
  end

  test "finish exposes the collected outputs without reading the bytes into the app" do
    start
    child = finish_child

    assert_equal({ "outcome" => "completed" }, ChildRuns.finish(@node_run))

    asset = @run.workflow_run_assets.find_by!(name: "run/report.md")
    assert_equal [ @node_run.id, "text/markdown", 8 ], [ asset.produced_by_step_run_id, asset.content_type, asset.file_size ]
    assert_equal "# Report", asset.file.read
    assert_not_equal child.workflow_run_assets.first.file.id, asset.file.id
    assert_equal "completed", @node_run.reload.state
  end

  test "a missing collected output fails the node" do
    start
    finish_child(file: nil)

    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run))
    assert_equal "Report finished without report.md.", @node_run.reload.error_message
  end

  test "a file a failed step of the child wrote is not collected" do
    start
    child = finish_child
    child.step_runs.where(step_id: @write.id).update_all(state: "failed")

    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run))
    assert_equal "Report finished without report.md.", @node_run.reload.error_message
  end

  test "a child that failed fails the node with its reason" do
    start
    child = finish_child(state: "failed", file: nil)
    child.update_columns(failure_reason: "budget_exceeded")

    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run))
    assert_equal "Report ended failed: budget_exceeded", @node_run.reload.error_message
  end

  test "a failed child with no reason reads the failing step's error" do
    start
    child = finish_child(state: "failed", file: nil)
    create(:step_run, workflow_run: child, step: create(:step, workflow: @body, position: 5), state: "failed", error_message: "It broke")

    ChildRuns.finish(@node_run)

    assert_equal "Report ended failed: It broke", @node_run.reload.error_message
  end

  test "a failed child with no reason at all still gives one" do
    start
    finish_child(state: "failed", file: nil)

    ChildRuns.finish(@node_run)

    assert_equal "Report ended failed: no reason was recorded.", @node_run.reload.error_message
  end

  test "finish is idempotent once the node has ended" do
    start
    finish_child
    ChildRuns.finish(@node_run)

    assert_no_difference("WorkflowRunAsset.count") { assert_equal({ "outcome" => "completed" }, ChildRuns.finish(@node_run)) }
  end

  test "a stopped parent cancels the node" do
    start

    assert_equal({ "outcome" => "cancelled" }, ChildRuns.finish(@node_run, stopped: "cancelled"))
    assert_equal "cancelled", @node_run.reload.state
  end

  test "closed reports a stopped parent run" do
    start
    child = @node_run.child_runs.sole

    assert_equal({ "stop" => false, "cancelled" => false }, ChildRuns.closed(@node_run, child.id))
    @run.update_columns(stop_requested_at: Time.current)
    assert_equal({ "stop" => false, "cancelled" => true }, ChildRuns.closed(@node_run, child.id))
  end

  test "cancel_running cancels each open child and counts them" do
    start
    child = @node_run.child_runs.sole
    child.update_columns(state: "running")

    assert_equal 1, ChildRuns.cancel_running(@node_run, "Run cancelled")
    assert_equal "cancelled", child.reload.state
    assert_equal 0, ChildRuns.cancel_running(@node_run, "Run cancelled")
  end

  test "a child of an impersonated run is impersonated and may not mint public file links" do
    @run.update_columns(impersonated: true)
    start

    child = @node_run.child_runs.sole
    assert child.impersonated?
    assert_raises(Actions::FileLinks::Refused) do
      Actions::FileLinks.prepare({ "u" => { "$link" => "{{output:#{@write.id}:report.md}}" } }, workflow_run: child, project: @project)
    end
  end

  test "a child of an ordinary run is not impersonated" do
    start

    assert_not @node_run.child_runs.sole.impersonated?
  end

  test "enqueue takes project, user, team and mode from the parent whatever the caller passes" do
    other_project = create(:project, company: @company, owner: @user)
    stranger = create(:user, company: @company)
    create(:agent_credential, user: stranger, company: @company)
    @run.update_columns(mode: "interactive")

    child = WorkflowService.enqueue(workflow: @body, project: other_project, user: stranger, source: :web, mode: :non_interactive,
                                    inputs: { "client" => "Acme" }, parent_step_run: @node_run, item_index: 0)

    assert child.persisted?, child.errors.full_messages.to_sentence
    assert_equal [ @project.id, @user.id, "parent_step", "interactive" ], [ child.project_id, child.user_id, child.source, child.mode ]
  end

  test "the RecordNotUnique rescue returns the child a concurrent start created" do
    start
    existing = @node_run.child_runs.sole

    assert_no_difference("WorkflowRun.count") do
      assert_equal existing, ChildRuns.send(:create_child, @node_run, @body, 0, nil)
    end
  end

  test "a redelivered start that now succeeds clears the old refusal text" do
    config = @node.kind_config
    @node.update_columns(kind_config: node_config(inputs: {}))
    assert_equal "refused", start.dig("items", 0, "state")
    assert @node_run.reload.error_message.present?

    @node.update_columns(kind_config: config)

    assert_equal "to_start", start.dig("items", 0, "state")
    assert_nil @node_run.reload.error_message
  end

  test "finish with no child and no recorded reason still says why" do
    start
    @node_run.child_runs.destroy_all
    @node_run.update_columns(error_message: nil)

    ChildRuns.finish(@node_run)

    assert_equal "Report ended refused: no reason was recorded.", @node_run.reload.error_message
  end

  test "finish names a body from another project generically" do
    foreign = create(:workflow, scope: create(:project, company: @company, owner: @user), name: "Elsewhere")
    @node.update_columns(kind_config: node_config(workflow_id: foreign.id))
    @node_run.update_columns(state: "running", error_message: "boom")

    ChildRuns.finish(@node_run)

    assert_equal "The workflow ended refused: boom", @node_run.reload.error_message
  end

  test "an output binding whose file name cannot be a reference refuses the item instead of raising" do
    @node.update_columns(kind_config: node_config(inputs: { "client" => { "output" => { "step" => @node.id, "file" => "a\nb" } } }))

    assert_equal "refused", start.dig("items", 0, "state")
    assert_match(/\Aclient: the file a\nb is not available/, @node_run.reload.error_message)
  end

  test "cancel_running keeps its reason for the cancelled node" do
    start

    ChildRuns.cancel_running(@node_run, "Run cancelled")

    assert_equal "Run cancelled", @node_run.reload.error_message
    ChildRuns.finish(@node_run, stopped: "cancelled")
    assert_equal "Run cancelled", @node_run.reload.error_message
  end

  test "closed reports a cancelled parent run even without a stop request" do
    start
    @run.update_columns(state: "cancelled", stop_requested_at: nil)

    assert_equal({ "stop" => false, "cancelled" => true }, ChildRuns.closed(@node_run, @node_run.child_runs.sole.id))
  end

  test "a later missing collect entry leaves nothing attached" do
    @node.update_columns(kind_config: node_config(collect: [ { "step_key" => @write.id.to_s, "output_name" => "report.md" }, { "step_key" => @write.id.to_s, "output_name" => "gone.md" } ]))
    start
    finish_child

    assert_no_difference("WorkflowRunAsset.count") { assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run)) }
    assert_equal "Report finished without gone.md.", @node_run.reload.error_message
  end

  test "collecting twice adds nothing the second time" do
    start
    child = finish_child
    Workflows::CollectedOutput.single!(@node_run, child)

    assert_no_difference("WorkflowRunAsset.count") { Workflows::CollectedOutput.single!(@node_run, child) }
  end

  test "a copy that fails part way leaves no asset and no stored object behind" do
    other = create(:step, workflow: @body, name: "Other", position: 2, output_asset_specs: [ { "name" => "second.md" } ])
    @node.update_columns(kind_config: node_config(collect: [ { "step_key" => @write.id.to_s, "output_name" => "report.md" }, { "step_key" => other.id.to_s, "output_name" => "second.md" } ]))
    start
    child = finish_child
    run = create(:step_run, workflow_run: child, step: other, state: "completed")
    broken = child.workflow_run_assets.create!(name: "second.md", produced_by_step_run: run, content_type: "text/markdown", file_size: 1,
                                               s3_key: "workflow_runs/#{child.id}/steps/#{run.id}/second.md", file: StringIO.new("x"))
    broken.update_columns(file_data: broken.file_data.merge("metadata" => broken.file_data["metadata"].merge("size" => 2.gigabytes)))
    store = Shrine.storages[:store].instance_variable_get(:@store)
    before = store.size

    assert_no_difference("WorkflowRunAsset.count") do
      assert_raises(ActiveRecord::RecordInvalid) { Workflows::CollectedOutput.single!(@node_run, child) }
    end
    assert_equal before, store.size
  end

  test "the copy's key is where the uploader stores it" do
    start
    finish_child
    ChildRuns.finish(@node_run)

    asset = @run.workflow_run_assets.find_by!(name: "run/report.md")
    assert_match(%r{\Aworkflow_runs/#{@run.id}/steps/#{@node_run.id}/}, asset.file.id)
    assert_equal asset.file.id, asset.s3_key
  end

  test "an input bound to nothing refuses the item and names the input instead of raising" do
    [ {}, nil, { "output" => nil } ].each do |binding|
      @node.update_columns(kind_config: node_config(inputs: { "client" => binding }))
      @node_run.update_columns(state: "pending", error_message: nil)

      result = start

      assert_equal "refused", result.dig("items", 0, "state")
      assert_match(/\Aclient: no value is set/, @node_run.reload.error_message)
    end
    assert_equal 0, @node_run.child_runs.count
  end

  test "a failure of the commit itself keeps the files the copy stored" do
    start
    child = finish_child
    WorkflowRunAsset.after_commit(:fail_after_commit_for_test)
    WorkflowRunAsset.define_method(:fail_after_commit_for_test) { raise "connection lost after commit" }

    assert_raises(RuntimeError) { Workflows::CollectedOutput.single!(@node_run, child) }

    copied = @run.workflow_run_assets.find_by!(name: "run/report.md")
    assert copied.file.exists?
  ensure
    WorkflowRunAsset.skip_callback(:commit, :after, :fail_after_commit_for_test)
    WorkflowRunAsset.remove_method(:fail_after_commit_for_test)
  end

  test "collecting locks the step run inside its transaction so an overlapping attempt waits for it" do
    start
    child = finish_child
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }

    Workflows::CollectedOutput.single!(@node_run, child)
    ActiveSupport::Notifications.unsubscribe(subscriber)

    lock = statements.index { |sql| sql.include?('FROM "step_runs"') && sql.include?("FOR UPDATE") }
    insert = statements.index { |sql| sql.include?('INSERT INTO "workflow_run_assets"') }
    assert lock, "no row lock on the step run"
    assert_operator lock, :<, insert
  end
end
