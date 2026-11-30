# frozen_string_literal: true

require "test_helper"

class Workflows::RunGraphTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    create(:agent_credential, user: @user, company: @company)
    with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        @condition = @workflow.steps.create!(name: "Is it on", kind: "action", agent: nil,
                                             kind_config: { "target" => "condition", "expression" => "a", "arguments" => { "a" => "{{context:a}}" } })
        @post = @workflow.steps.create!(name: "Post", kind: "agent", depends_on_step_ids: [ @condition.id ],
                                        branch_dependencies: { @condition.id.to_s => "then" })
      end
    end
  end

  def expected_edge = { "deps" => [ @condition.id ], "branches" => { @condition.id.to_s => "then" }, "condition" => false, "name" => "Post" }

  test "the snapshot holds live steps with their deps, branches, condition flag and name" do
    graph = Workflows::RunGraph.snapshot(@workflow)

    assert_equal({ "deps" => [], "branches" => {}, "condition" => true, "name" => "Is it on" }, graph[@condition.id.to_s])
    assert_equal expected_edge, graph[@post.id.to_s]
  end

  test "a deleted step is not in the graph and is not a dependency" do
    gone = create(:step, workflow: @workflow, name: "Gone", position: 9)
    @post.update_columns(depends_on_step_ids: [ @condition.id, gone.id ])
    gone.soft_delete!

    graph = Workflows::RunGraph.snapshot(@workflow)

    assert_not graph.key?(gone.id.to_s)
    assert_equal [ @condition.id ], graph[@post.id.to_s]["deps"]
  end

  test "enqueue freezes the graph" do
    run = WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :web)
    assert run.persisted?, run.errors.full_messages.to_sentence
    assert_equal expected_edge, run.step_graph[@post.id.to_s]

    @post.update_columns(branch_dependencies: { @condition.id.to_s => "else" })

    assert_equal expected_edge, Workflows::RunGraph.for(run.reload)[@post.id.to_s]
  end

  test "a run without a snapshot reads the live steps" do
    run = create(:workflow_run, project: @project, workflow: @workflow, user: @user)
    assert_nil run.step_graph
    @post.update_columns(branch_dependencies: { @condition.id.to_s => "else" })

    assert_equal({ @condition.id.to_s => "else" }, Workflows::RunGraph.for(run.reload)[@post.id.to_s]["branches"])
  end

  test "a recorded empty graph is not replaced by the live steps" do
    run = create(:workflow_run, project: @project, workflow: @workflow, user: @user, step_graph: {})

    assert_equal({}, Workflows::RunGraph.for(run.reload))
  end

  test "a run's graph cannot be changed after it starts" do
    run = WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :web)

    assert_raises(ActiveRecord::ReadonlyAttributeError) { run.update!(step_graph: {}) }
    assert_equal expected_edge, run.reload.step_graph[@post.id.to_s]
  end
end
