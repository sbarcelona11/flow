# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::WorkflowRunsApproveItemsTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @admin = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @starter = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @stranger = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @admin)
    @project.add_collaborator(@starter)
    inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ]
    @body = create(:workflow, scope: @project, name: "Per item", config: { "inputs" => inputs })
    @write = create(:step, workflow: @body, name: "Write", position: 1)
    @approval_step = create(:step, workflow: @body, name: "Sign off", position: 2, kind: "approval", agent: nil, depends_on_step_ids: [ @write.id ])
    @parent = create(:workflow, scope: @project, name: "Parent")
    node = with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        create(:step, workflow: @parent, name: "Each", position: 1, kind: "run_workflow", agent: nil,
                      kind_config: { "workflow_id" => @body.id, "for_each" => { "items" => { "context" => "input.list" } } })
      end
    end
    @run = create(:workflow_run, :running, workflow: @parent, project: @project, user: @starter)
    @node_run = create(:step_run, workflow_run: @run, step: node, state: "running")
    @items = []
    @node_run.update_columns(loop_items: @items)
    @first = add_item
    @second = add_item
    TemporalService.stubs(:send_signal).returns({ ok: true })
  end

  teardown { Bullet.enable = true }

  def add_item
    index = @items.size
    child = create(:workflow_run, :running, workflow: @body, project: @project, user: @starter, parent_step_run: @node_run, item_index: index)
    producer = create(:step_run, workflow_run: child, step: @write, state: "completed")
    approval = create(:step_run, workflow_run: child, step: @approval_step, state: "waiting_input")
    child.workflow_run_assets.create!(name: "draft.md", produced_by_step_run: producer, content_type: "text/markdown", file_size: 5,
                                      file: WorkflowRunAssetUploader.upload(StringIO.new("Hello"), :store))
    @items << { "index" => index, "key" => "client-#{index}", "value" => {}, "run_id" => child.id }
    @node_run.update_columns(loop_items: @items)
    approval
  end

  def item_params(approval, token: nil)
    { approval_step_run_id: approval.id.to_s, token: token || Workflows::ApprovalReview.token(approval.reload) }
  end

  def approve(items, step_run_id: @node_run.id, **extra)
    post approve_items_company_project_workflow_run_path(@project, @run), params: { step_run_id: step_run_id, items: items, **extra }
  end

  test "approves the ticked items and says how many" do
    sign_in_as(@starter)

    approve([ item_params(@first), item_params(@second) ], note: "ok")

    assert_redirected_to company_project_workflow_run_path(@project, @run)
    assert_equal "Approved 2 of 2.", flash[:notice]
    assert_nil flash[:alert]
    assert_equal %w[completed completed], [ @first.reload.state, @second.reload.state ]
    assert_includes @first.step_note, "approved in bulk (1 of 2): ok"
  end

  test "names the skipped items in the notice when only some are approved" do
    sign_in_as(@starter)

    approve([ item_params(@first), item_params(@second, token: "stale") ])

    assert_equal "Approved 1 of 2. 1 skipped: client-1 (#{Workflows::BulkApproval::CHANGED}).", flash[:notice]
    assert_equal "waiting_input", @second.reload.state
  end

  test "an alert when nothing is approved" do
    sign_in_as(@starter)

    approve([ item_params(@first, token: "stale"), { approval_step_run_id: "0", token: "x" } ])

    assert_nil flash[:notice]
    assert_equal "Approved 0 of 2. 2 skipped: client-0 (#{Workflows::BulkApproval::CHANGED}), an unlisted item (#{Workflows::BulkApproval::NOT_LISTED}).", flash[:alert]
  end

  test "a long skipped list is cut so the flash stays small" do
    sign_in_as(@starter)

    approve([ item_params(@first, token: "stale") ] * 8)

    assert_includes flash[:alert], "8 skipped:"
    assert_includes flash[:alert], ", and 3 more."
  end

  test "more than 100 items is refused with nothing approved" do
    sign_in_as(@starter)
    TemporalService.expects(:send_signal).never

    approve([ item_params(@first) ] * 101)

    assert_response :unprocessable_entity
    assert_equal "waiting_input", @first.reload.state
  end

  test "malformed items are refused, never a 500" do
    sign_in_as(@starter)
    TemporalService.expects(:send_signal).never
    path = approve_items_company_project_workflow_run_path(@project, @run)

    [ { items: "x" }, { items: [ "x" ] }, { items: { a: 1 } }, { items: [ { approval_step_run_id: [ 1 ], token: "t" } ] },
      { items: [ { approval_step_run_id: "1", token: { a: 1 } } ] }, {} ].each do |extra|
      post path, params: { step_run_id: @node_run.id }.merge(extra)

      assert_response :unprocessable_entity
    end
    assert_equal "waiting_input", @first.reload.state
  end

  test "an empty list of items is refused" do
    sign_in_as(@starter)

    post approve_items_company_project_workflow_run_path(@project, @run), params: { step_run_id: @node_run.id, items: [] }, as: :json

    assert_response :unprocessable_entity
  end

  test "a step run that is not a For each of this run is refused" do
    sign_in_as(@starter)
    other_run = create(:workflow_run, :running, workflow: @parent, project: @project, user: @starter)
    foreign_node = create(:step_run, workflow_run: other_run, step: @node_run.step, state: "running")
    foreign_node.update_columns(loop_items: [])
    TemporalService.expects(:send_signal).never

    [ foreign_node.id, @first.id, 0 ].each do |id|
      approve([ item_params(@first) ], step_run_id: id)

      assert_response :unprocessable_entity
    end
    assert_equal "waiting_input", @first.reload.state
  end

  test "a person who is not a member of the project is refused and nothing changes" do
    sign_in_as(@stranger)
    TemporalService.expects(:send_signal).never

    approve([ item_params(@first) ])

    assert_response :not_found
    assert_equal "waiting_input", @first.reload.state
  end

  test "a signed-out request is refused" do
    TemporalService.expects(:send_signal).never

    post approve_items_company_project_workflow_run_path(@project, @run, company_slug: @company.slug),
         params: { step_run_id: @node_run.id, items: [ item_params(@first) ] }

    assert_redirected_to login_path
    assert_equal "waiting_input", @first.reload.state
  end

  test "a collaborator who does not run it is refused by the same rule as approve_step" do
    other = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(other)
    sign_in_as(other)
    TemporalService.expects(:send_signal).never

    approve([ item_params(@first) ])

    assert_equal "waiting_input", @first.reload.state
    assert_not_nil flash[:alert]
  end
end
