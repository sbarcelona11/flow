# frozen_string_literal: true

require "test_helper"

class Workflows::BulkApprovalTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @admin = create(:user, :admin, company: @company)
    @owner = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @owner)
    @body, @write, @approval_step = build_body(@project)
    @parent = create(:workflow, scope: @project, name: "Parent")
    @node = build_node(@parent, @body)
    @run = create(:workflow_run, :running, workflow: @parent, project: @project, user: @owner)
    @node_run = create(:step_run, workflow_run: @run, step: @node, state: "running")
    @node_run.update_columns(loop_items: [])
    @items = []
    TemporalService.stubs(:send_signal).returns({ ok: true })
  end

  def build_body(project)
    inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ]
    body = create(:workflow, scope: project, name: "Per item", config: { "inputs" => inputs })
    write = create(:step, workflow: body, name: "Write", position: 1)
    approval = create(:step, workflow: body, name: "Sign off", position: 2, kind: "approval", agent: nil, depends_on_step_ids: [ write.id ])
    [ body, write, approval ]
  end

  def build_node(parent, body)
    with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        create(:step, workflow: parent, name: "Each", position: 1, kind: "run_workflow", agent: nil,
                      kind_config: { "workflow_id" => body.id, "for_each" => { "items" => { "context" => "input.list" } } })
      end
    end
  end

  def add_item(key: nil, state: "waiting_input", text: "Hello")
    index = @items.size
    child = create(:workflow_run, :running, workflow: @body, project: @project, user: @owner, parent_step_run: @node_run, item_index: index)
    write_run = create(:step_run, workflow_run: child, step: @write, state: "completed")
    approval_run = create(:step_run, workflow_run: child, step: @approval_step, state: state)
    asset = add_asset(child, write_run, "draft.md", text)
    @items << { "index" => index, "key" => key || "item-#{index}", "value" => {}, "run_id" => child.id }
    @node_run.update_columns(loop_items: @items)
    { child: child, approval: approval_run, write: write_run, asset: asset }
  end

  def add_asset(child, producer, name, text)
    child.workflow_run_assets.create!(name: name, produced_by_step_run: producer, content_type: "text/markdown", file_size: text.bytesize,
                                      file: WorkflowRunAssetUploader.upload(StringIO.new(text), :store))
  end

  def request_for(item, token: nil)
    { approval_step_run_id: item[:approval].id, token: token || Workflows::ApprovalReview.token(item[:approval].reload) }
  end

  def bulk(items, user: @admin, note: nil, step_run: @node_run)
    Workflows::BulkApproval.call(step_run: step_run.reload, user: user, items: items, note: note)
  end

  test "approves each listed item whose token matches, each with its own note and signal" do
    first = add_item
    second = add_item
    TemporalService.expects(:send_signal).with("workflow-execution-#{first[:child].id}", "step_completed", first[:approval].id).once.returns({ ok: true })
    TemporalService.expects(:send_signal).with("workflow-execution-#{second[:child].id}", "step_completed", second[:approval].id).once.returns({ ok: true })

    result = bulk([ request_for(first), request_for(second) ], note: "looks good")

    assert_equal({ approved: 2, skipped: [] }, result)
    assert_equal %w[completed completed], [ first[:approval].reload.state, second[:approval].reload.state ]
    assert_includes first[:approval].step_note, "approved in bulk (1 of 2): looks good"
    assert_includes second[:approval].step_note, "approved in bulk (2 of 2): looks good"
    assert_includes first[:approval].step_note, "Approved by"
  end

  test "an item the token no longer matches is skipped as changed and the others go on" do
    changed = add_item
    fine = add_item
    stale = request_for(changed)
    travel 1.minute do
      add_asset(changed[:child], changed[:write], "draft.md", "Edited after the list loaded")
    end

    result = bulk([ stale, request_for(fine) ])

    assert_equal 1, result[:approved]
    assert_equal [ { index: 0, key: "item-0", reason: Workflows::BulkApproval::CHANGED } ], result[:skipped]
    assert_equal "waiting_input", changed[:approval].reload.state
    assert_equal "completed", fine[:approval].reload.state
  end

  test "a wrong token is skipped as changed" do
    item = add_item

    result = bulk([ request_for(item, token: "0" * 64) ])

    assert_equal 0, result[:approved]
    assert_equal [ Workflows::BulkApproval::CHANGED ], result[:skipped].map { |entry| entry[:reason] }
    assert_equal "waiting_input", item[:approval].reload.state
  end

  test "a newer output or a started revision changes the token" do
    with_asset = add_item
    revised = add_item
    asset_request = request_for(with_asset)
    revised_request = request_for(revised)
    travel 1.minute do
      add_asset(with_asset[:child], with_asset[:write], "other.md", "A new file")
      revised[:approval].touch
    end

    result = bulk([ asset_request, revised_request ])

    assert_equal 0, result[:approved]
    assert_equal [ Workflows::BulkApproval::CHANGED ] * 2, result[:skipped].map { |entry| entry[:reason] }
  end

  test "an approval step run that is not in the listing is not listed and nothing changes" do
    listed = add_item
    other_run = create(:workflow_run, :running, workflow: @body, project: @project, user: @owner)
    foreign_write = create(:step_run, workflow_run: other_run, step: @write, state: "completed")
    foreign = create(:step_run, workflow_run: other_run, step: @approval_step, state: "waiting_input")
    add_asset(other_run, foreign_write, "draft.md", "x")
    foreign_request = { approval_step_run_id: foreign.id, token: Workflows::ApprovalReview.token(foreign.reload) }
    TemporalService.expects(:send_signal).with("workflow-execution-#{listed[:child].id}", "step_completed", listed[:approval].id).once.returns({ ok: true })

    result = bulk([ foreign_request, request_for(listed), { approval_step_run_id: 0, token: "x" } ])

    assert_equal 1, result[:approved]
    assert_equal [ Workflows::BulkApproval::NOT_LISTED ] * 2, result[:skipped].map { |entry| entry[:reason] }
    assert_equal "waiting_input", foreign.reload.state
  end

  test "an approval of another project or company is not listed" do
    other_company = create(:company)
    other_owner = create(:user, company: other_company)
    other_project = create(:project, company: other_company, owner: other_owner)
    sibling_project = create(:project, company: @company, owner: @owner)
    requests = [ other_project, sibling_project ].map do |project|
      body, write, approval_step = build_body(project)
      run = create(:workflow_run, :running, workflow: body, project: project, user: project.owner)
      producer = create(:step_run, workflow_run: run, step: write, state: "completed")
      approval = create(:step_run, workflow_run: run, step: approval_step, state: "waiting_input")
      add_asset(run, producer, "draft.md", "x")
      { approval: approval, request: { approval_step_run_id: approval.id, token: Workflows::ApprovalReview.token(approval.reload) } }
    end
    TemporalService.expects(:send_signal).never

    result = bulk(requests.map { |entry| entry[:request] })

    assert_equal 0, result[:approved]
    assert_equal [ Workflows::BulkApproval::NOT_LISTED ] * 2, result[:skipped].map { |entry| entry[:reason] }
    assert_equal %w[waiting_input waiting_input], requests.map { |entry| entry[:approval].reload.state }
  end

  test "a second open approval of a listed child that the list does not show is not listed" do
    item = add_item
    later = create(:step_run, workflow_run: item[:child], step: @approval_step, state: "waiting_input")
    request = { approval_step_run_id: later.id, token: Workflows::ApprovalReview.token(later.reload) }
    TemporalService.expects(:send_signal).never

    result = bulk([ request ])

    assert_equal 0, result[:approved]
    assert_equal [ Workflows::BulkApproval::NOT_LISTED ], result[:skipped].map { |entry| entry[:reason] }
    assert_equal "waiting_input", later.reload.state
  end

  test "a person who may not decide an item gets the decider refusal and the others are approved" do
    reviewer = create(:user, company: @company)
    @project.add_collaborator(reviewer)
    mine = add_item
    theirs = add_item
    mine[:approval].update_columns(reviewer_user_ids: [ reviewer.id ])
    theirs[:approval].update_columns(reviewer_user_ids: [ @admin.id ])

    result = bulk([ request_for(theirs), request_for(mine) ], user: reviewer)

    assert_equal 1, result[:approved]
    assert_equal [ Approvals::Deciders.refusal(theirs[:approval].reload) ], result[:skipped].map { |entry| entry[:reason] }
    assert_equal "completed", mine[:approval].reload.state
    assert_equal "waiting_input", theirs[:approval].reload.state
  end

  test "an item decided by someone else after the list was read is skipped as already decided" do
    item = add_item(key: "client-a")
    other = add_item
    requests = [ request_for(item), request_for(other) ]
    assert WorkflowService.resolve_approval(step_run: item[:approval], user: @admin, decision: :approve)[:ok]

    result = bulk(requests)

    assert_equal({ approved: 1, skipped: [ { index: 0, key: "client-a", reason: Workflows::BulkApproval::ALREADY_DECIDED } ] }, result)
  end

  test "an item rejected by someone else is also already decided" do
    item = add_item
    requests = [ request_for(item) ]
    assert WorkflowService.resolve_approval(step_run: item[:approval], user: @admin, decision: :reject)[:ok]

    result = bulk(requests)

    assert_equal [ Workflows::BulkApproval::ALREADY_DECIDED ], result[:skipped].map { |entry| entry[:reason] }
  end

  test "a finished step run of an own child that is not an approval is not listed" do
    item = add_item

    result = bulk([ { approval_step_run_id: item[:write].id, token: "x" } ])

    assert_equal [ Workflows::BulkApproval::NOT_LISTED ], result[:skipped].map { |entry| entry[:reason] }
  end

  test "a decided approval of a run outside the For each stays not listed" do
    stranger_run = create(:workflow_run, :running, workflow: @body, project: @project, user: @owner)
    foreign = create(:step_run, workflow_run: stranger_run, step: @approval_step, state: "completed")
    pending = add_item(state: "pending")
    add_item

    result = bulk([ { approval_step_run_id: foreign.id, token: "x" }, { approval_step_run_id: pending[:approval].id, token: "x" } ])

    assert_equal [ Workflows::BulkApproval::NOT_LISTED ] * 2, result[:skipped].map { |entry| entry[:reason] }
  end

  test "the same item sent twice is decided once and the second is already decided" do
    item = add_item
    TemporalService.expects(:send_signal).once.returns({ ok: true })

    result = bulk([ request_for(item), request_for(item) ])

    assert_equal 1, result[:approved]
    assert_equal [ Workflows::BulkApproval::ALREADY_DECIDED ], result[:skipped].map { |entry| entry[:reason] }
    assert_equal 1, item[:approval].reload.step_note.scan("Approved by").size
  end

  test "a copy of an item that was skipped keeps the reason of the skip, not already decided" do
    item = add_item

    result = bulk([ request_for(item, token: "stale"), request_for(item, token: "stale") ])

    assert_equal [ Workflows::BulkApproval::CHANGED ] * 2, result[:skipped].map { |entry| entry[:reason] }
  end

  test "an item whose child run is cancelled is skipped as stopping and starts no work" do
    item = add_item(key: "client-a")
    other = add_item
    request = request_for(item)
    WorkflowService.cancel(run: item[:child])
    TemporalService.expects(:send_signal).with("workflow-execution-#{other[:child].id}", "step_completed", other[:approval].id).once.returns({ ok: true })

    result = bulk([ request, request_for(other) ])

    assert_equal 1, result[:approved]
    assert_equal [ { index: 0, key: "client-a", reason: Workflows::BulkApproval::STOPPING } ], result[:skipped]
    assert_not_equal "completed", item[:approval].reload.state
  end

  test "an item whose child run has a stop requested is skipped as stopping" do
    item = add_item
    other = add_item
    requests = [ request_for(item), request_for(other) ]
    item[:child].update_columns(stop_requested_at: Time.current)
    TemporalService.expects(:send_signal).with("workflow-execution-#{other[:child].id}", "step_completed", other[:approval].id).once.returns({ ok: true })

    result = bulk(requests)

    assert_equal 1, result[:approved]
    assert_equal [ Workflows::BulkApproval::STOPPING ], result[:skipped].map { |entry| entry[:reason] }
    assert_equal "waiting_input", item[:approval].reload.state
  end

  test "every item is skipped as stopping when the parent run has a stop requested or is cancelled" do
    first = add_item
    second = add_item
    requests = [ request_for(first), request_for(second) ]
    TemporalService.expects(:send_signal).never

    @run.update_columns(stop_requested_at: Time.current)
    stop_requested = bulk(requests)
    @run.update_columns(stop_requested_at: nil, state: "cancelled")
    cancelled = bulk(requests)

    [ stop_requested, cancelled ].each do |result|
      assert_equal 0, result[:approved]
      assert_equal [ Workflows::BulkApproval::STOPPING ] * 2, result[:skipped].map { |entry| entry[:reason] }
    end
    assert_equal %w[waiting_input waiting_input], [ first[:approval].reload.state, second[:approval].reload.state ]
  end

  test "an approval that raises is skipped and the rest are still approved" do
    broken = add_item
    fine = add_item
    WorkflowService.stubs(:resolve_approval).with(has_entries(step_run: broken[:approval])).raises(ActiveRecord::StatementInvalid, "boom")
    WorkflowService.stubs(:resolve_approval).with(has_entries(step_run: fine[:approval])).returns({ ok: true })
    Rails.error.stubs(:report)

    result = bulk([ request_for(broken), request_for(fine) ])

    assert_equal 1, result[:approved]
    assert_equal [ { index: 0, key: "item-0", reason: Workflows::BulkApproval::FAILED } ], result[:skipped]
  end

  test "more than the cap is refused before any change" do
    item = add_item
    TemporalService.expects(:send_signal).never
    requests = [ request_for(item) ] * (Workflows::BulkApproval::MAX_ITEMS + 1)

    assert_raises(Workflows::BulkApproval::TooMany) { bulk(requests) }
    assert_equal "waiting_input", item[:approval].reload.state
  end

  test "exactly the cap is accepted" do
    item = add_item
    requests = [ request_for(item) ] * Workflows::BulkApproval::MAX_ITEMS

    result = bulk(requests)

    assert_equal 1, result[:approved]
    assert_equal Workflows::BulkApproval::MAX_ITEMS - 1, result[:skipped].size
  end

  test "a step run that is not a For each approves nothing" do
    item = add_item
    plain = create(:step_run, workflow_run: @run, step: create(:step, workflow: @parent, name: "Plain", position: 2), state: "running")

    result = bulk([ request_for(item) ], step_run: plain)

    assert_equal 0, result[:approved]
    assert_equal [ Workflows::BulkApproval::NOT_LISTED ], result[:skipped].map { |entry| entry[:reason] }
  end
end
