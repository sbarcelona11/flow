# frozen_string_literal: true

require "test_helper"

class WorkflowServiceChildRunsTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project, name: "Tree")
    @step = create(:step, workflow: @workflow, position: 1)
    @root = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
    @child = child_of(@root)
    @grandchild = child_of(@child)
    Rails.logger.stubs(:info)
    Rails.logger.stubs(:warn)
    Rails.logger.stubs(:error)
  end

  def child_of(parent_run, **attrs)
    node = create(:step_run, workflow_run: parent_run, step: @step, state: "running")
    create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user, source: "parent_step", parent_step_run: node,
                                    root_run: parent_run.root_run || parent_run, **attrs)
  end

  test "cancel reaches grandchildren" do
    WorkflowService.cancel(run: @root)

    assert [ @child, @grandchild ].all? { |run| run.reload.stop_requested_at && run.state == "cancelled" }
    assert_equal "cancelled", @root.reload.state
  end

  test "a child's cancel ends before the parent's own does" do
    WorkflowService.cancel(run: @root)

    ended = [ @grandchild, @child, @root ].map { |run| run.reload.completed_at }
    assert ended.all?
    assert_equal ended.sort, ended
    assert_equal ended.uniq.size, ended.size
  end

  test "a child cancelled from its own page ends alone" do
    WorkflowService.cancel(run: @child)

    assert_equal %w[cancelled cancelled running], [ @child, @grandchild, @root ].map { |run| run.reload.state }
    assert_nil @root.reload.stop_requested_at
  end

  test "a child that already ended is left as it is" do
    @child.update_columns(state: "completed")

    WorkflowService.cancel(run: @root)

    assert_equal "completed", @child.reload.state
  end

  test "a closed child can't be retried from its page" do
    @child.update_columns(state: "failed")
    failed = create(:step_run, workflow_run: @child, step: @step, state: "failed")
    TemporalService.stubs(:workflow_open?).returns(false)

    assert_no_difference -> { WorkflowRun.count } do
      result = WorkflowService.retry_step(step_run: failed)

      assert_equal({ ok: false, error: "Retry this item from its parent run." }, result)
    end
  end

  test "an open child retries in place as any run does" do
    failed = create(:step_run, workflow_run: @child, step: @step, state: "failed")
    TemporalService.stubs(:workflow_open?).returns(true)
    TemporalService.stubs(:send_signal).returns({ ok: true })

    assert WorkflowService.retry_step(step_run: failed)[:ok]
  end

  test "a closed top-level run still retries as a new run" do
    @root.update_columns(state: "failed")
    failed = create(:step_run, workflow_run: @root, step: @step, state: "failed")
    TemporalService.stubs(:workflow_open?).returns(false)

    result = WorkflowService.retry_step(step_run: failed)

    assert_not_equal "Retry this item from its parent run.", result[:error]
  end

  test "child runs are not counted or charted by default" do
    assert_equal 1, WorkflowRunStatsService.new(@company, project: @project).call.in_progress
    assert_equal 1, WorkflowRunStatsService.new(@company).call.in_progress
    assert_equal 1, ProjectAnalyticsService.new(project: @project, user: @user, scope: "project", period: "30d").call.workflows_run
  end

  test "a child run has no task, so the board's recent runs never carry it" do
    board = create(:board, project: @project)
    task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    @root.update_columns(board_task_id: task.id)

    assert_nil @child.board_task_id
    assert_equal [ @root.id ], WorkflowRun.recent_by_task([ task.id ], limit: 5).fetch(task.id).map(&:id)
  end

  test "the chat's recent runs skip child runs" do
    context = { "chat" => { "provider" => "slack", "conversation" => { "id" => "C1" } } }
    [ @root, @child ].each { |run| run.update_columns(shared_context: context) }
    Chat::RunCatalog.stubs(:active_projects).returns([ @project ])

    runs = Chat::RecentRuns.for(@user, nil, provider: "slack", conversation_id: "C1")

    assert_equal [ @root.id ], runs.map(&:id)
  end
end
