# frozen_string_literal: true

require "test_helper"

class Workflows::BranchesTest < ActiveSupport::TestCase
  IDS = Hash.new { |h, k| h[k] = h.size + 1 }

  def id(name) = IDS[name]

  # spec: { name => [dep, ...] } where a dep is a name (ordinary edge) or [name, "then"|"else"] (branch edge).
  # Names referenced by a branch edge are conditions. `missing` names are edges to steps not in the graph.
  def branches(spec, verdicts = {})
    missing = verdicts.delete(:missing) || []
    conditions = spec.values.flatten(1).filter_map { |dep| dep.first if dep.is_a?(Array) }
    graph = spec.to_h do |name, deps|
      edges = deps.map { |dep| dep.is_a?(Array) ? dep : [ dep, nil ] }
      [ id(name).to_s, { "deps" => edges.map { |dep, _| id(dep) } - missing.map { |m| id(m) },
                         "branches" => edges.select(&:last).to_h { |dep, branch| [ id(dep).to_s, branch ] },
                         "condition" => conditions.include?(name), "name" => name.to_s } ]
    end
    Workflows::Branches.new(graph:, verdicts: verdicts.to_h { |name, verdict| [ id(name), verdict ] })
  end

  test "taken and not taken" do
    b = branches({ c: [], a: [ [ :c, "then" ] ], e: [ [ :c, "else" ] ] }, c: "then")
    assert_nil b.dead_cause(id(:a))
    assert_equal id(:c), b.dead_cause(id(:e))
  end

  test "a join of both branches runs" do
    assert_nil branches({ c: [], a: [ [ :c, "then" ] ], b: [ [ :c, "else" ] ], j: %i[a b] }, c: "else").dead_cause(id(:j))
    assert_nil branches({ c: [], a: [ [ :c, "then" ] ], b: [ [ :c, "else" ] ], j: %i[a b] }, c: "then").dead_cause(id(:j))
  end

  test "a step downstream of a single branch dies with it, through a chain" do
    b = branches({ c: [], a: [ [ :c, "then" ] ], a2: %i[a], a3: %i[a2] }, c: "else")
    assert_equal [ id(:c) ] * 3, %i[a a2 a3].map { |s| b.dead_cause(id(s)) }
  end

  test "a chain on the taken branch stays live" do
    b = branches({ c: [], a: [ [ :c, "then" ] ], a2: %i[a], a3: %i[a2] }, c: "then")
    assert_equal [ nil ] * 3, %i[a a2 a3].map { |s| b.dead_cause(id(s)) }
  end

  test "nested conditions die with the outer cause" do
    b = branches({ c1: [], c2: [ [ :c1, "then" ] ], x: [ [ :c2, "then" ] ], y: [ [ :c2, "else" ] ], j: %i[x y] }, c1: "else")
    assert_equal [ id(:c1) ] * 4, %i[c2 x y j].map { |s| b.dead_cause(id(s)) }
  end

  test "nested conditions when the outer is taken follow the inner verdict" do
    b = branches({ c1: [], c2: [ [ :c1, "then" ] ], x: [ [ :c2, "then" ] ], y: [ [ :c2, "else" ] ], j: %i[x y] }, c1: "then", c2: "else")
    assert_equal id(:c2), b.dead_cause(id(:x))
    assert_nil b.dead_cause(id(:y))
    assert_nil b.dead_cause(id(:j))
  end

  test "a join of the inner branches does not rescue the outer cause" do
    b = branches({ c1: [], c2: [ [ :c1, "then" ] ], x: [ [ :c2, "then" ] ], y: [ [ :c2, "else" ] ], j: %i[x y] }, c1: "else", c2: "then")
    assert_equal id(:c1), b.dead_cause(id(:j))
  end

  test "a step after both branches of a condition and an unrelated live step runs" do
    b = branches({ c: [], a: [ [ :c, "then" ] ], e: [ [ :c, "else" ] ], free: [], j: %i[a e free] }, c: "then")
    assert_nil b.dead_cause(id(:j))
  end

  test "a live edge that does not come through the condition does not join" do
    assert_equal id(:c), branches({ c: [], ap: [], s: [ :ap, [ :c, "then" ] ] }, c: "else").dead_cause(id(:s))
  end

  test "an ordinary edge from the condition does not join" do
    assert_equal id(:c), branches({ c: [], ap: [ :c ], s: [ :ap, [ :c, "then" ] ] }, c: "else").dead_cause(id(:s))
  end

  test "an ordinary path through a taken edge joins" do
    b = branches({ c: [], a: [ [ :c, "then" ] ], ap: %i[a], s: [ :ap, [ :c, "else" ] ] }, c: "then")
    assert_nil b.dead_cause(id(:s))
  end

  test "a join with an unrelated dead edge stays dead" do
    g = { c: [], c2: [], a: [ [ :c, "then" ] ], b: [ [ :c, "else" ] ], j: [ :a, :b, [ :c2, "else" ] ] }
    assert_equal id(:c2), branches(g, c: "then", c2: "then").dead_cause(id(:j))
  end

  test "a condition without a verdict kills both branches" do
    b = branches({ c: [], a: [ [ :c, "then" ] ], e: [ [ :c, "else" ] ] })
    assert_equal [ id(:c), id(:c) ], [ b.dead_cause(id(:a)), b.dead_cause(id(:e)) ]
  end

  test "a condition that is itself dead kills both of its branches and their dependents" do
    b = branches({ c1: [], c2: [ [ :c1, "then" ] ], a: [ [ :c2, "then" ] ], e: [ [ :c2, "else" ] ], after: %i[a] }, c1: "else", c2: "then")
    assert_equal [ id(:c1) ] * 3, %i[a e after].map { |s| b.dead_cause(id(s)) }
  end

  test "a branch edge with a blank value never fails open as an ordinary edge" do
    [ nil, false, "" ].each do |blank|
      graph = { "1" => { "deps" => [], "branches" => {}, "condition" => true, "name" => "c" },
                "2" => { "deps" => [ 1 ], "branches" => { "1" => blank }, "condition" => false, "name" => "a" } }
      b = Workflows::Branches.new(graph:, verdicts: { 1 => "then" })
      assert_equal 1, b.dead_cause(2), "a #{blank.inspect} branch value must not run the step"
    end
  end

  test "a branch edge from a step that is not a condition kills the step" do
    b = Workflows::Branches.new(
      graph: { "1" => { "deps" => [], "branches" => {}, "condition" => false, "name" => "Plain" },
               "2" => { "deps" => [ 1 ], "branches" => { "1" => "then" }, "condition" => false, "name" => "S" } },
      verdicts: { 1 => "then" }
    )
    assert_equal 1, b.dead_cause(2)
  end

  test "an unrelated step has no cause" do
    b = branches({ c: [], a: [ [ :c, "then" ] ], other: [] }, c: "then")
    assert_nil b.dead_cause(id(:other))
    assert_nil b.reason(id(:other))
  end

  test "a step missing from the graph is dead" do
    b = branches({ c: [] })
    assert_equal 999_999, b.dead_cause(999_999)
    assert_equal "Step not in this run's frozen graph", b.reason(999_999)
  end

  test "without a graph there is no branch logic" do
    b = Workflows::Branches.new(graph: nil, verdicts: {})
    assert_nil b.dead_cause(1)
    assert_nil b.reason(1)
  end

  test "edges from deleted steps are ignored" do
    assert_nil branches({ c: [], a: [ [ :c, "then" ], :gone ] }, c: "then", missing: [ :gone ]).dead_cause(id(:a))
  end

  test "a dependency absent from the graph is ignored" do
    b = Workflows::Branches.new(
      graph: { "10" => { "deps" => [ 77 ], "branches" => {}, "condition" => false, "name" => "S" } }, verdicts: {}
    )
    assert_nil b.dead_cause(10)
  end

  test "a cycle fails closed and does not hang" do
    b = Workflows::Branches.new(
      graph: { "1" => { "deps" => [ 2 ], "branches" => {}, "condition" => false, "name" => "A" },
               "2" => { "deps" => [ 1 ], "branches" => {}, "condition" => false, "name" => "B" } },
      verdicts: {}
    )
    assert_not_nil b.dead_cause(1)
    assert_not_nil b.dead_cause(2)
  end

  test "the reason names the condition" do
    b = branches({ c: [], e: [ [ :c, "else" ] ] }, c: "then")
    assert_equal "Branch not taken (c)", b.reason(id(:e))
  end

  test "graph keys given as integers are accepted" do
    b = Workflows::Branches.new(
      graph: { 1 => { "deps" => [], "branches" => {}, "condition" => true, "name" => "C" },
               2 => { "deps" => [ 1 ], "branches" => { "1" => "then" }, "condition" => false, "name" => "S" } },
      verdicts: { 1 => "else" }
    )
    assert_equal 1, b.dead_cause(2)
  end
end

class Workflows::BranchesForRunTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    create(:agent_credential, user: @user, company: @company)
    with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        @condition = @workflow.steps.create!(name: "Is LinkedIn on", kind: "action", agent: nil,
                                             kind_config: { "target" => "condition", "expression" => "a", "arguments" => { "a" => "{{context:a}}" } })
        @post = @workflow.steps.create!(name: "Post", kind: "agent", position: 2, depends_on_step_ids: [ @condition.id ],
                                        branch_dependencies: { @condition.id.to_s => "then" })
        @else_step = @workflow.steps.create!(name: "Fallback", kind: "agent", position: 3, depends_on_step_ids: [ @condition.id ],
                                             branch_dependencies: { @condition.id.to_s => "else" })
      end
    end
    @run = WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :web)
    assert @run.persisted?, @run.errors.full_messages.to_sentence
  end

  def condition_run(state:, verdict:)
    create(:step_run, workflow_run: @run, step: @condition, state:, branch_verdict: verdict)
  end

  test "the verdict of a completed condition decides the branches" do
    condition_run(state: "completed", verdict: "else")
    b = Workflows::Branches.for_run(@run)

    assert_equal @condition.id, b.dead_cause(@post.id)
    assert_nil b.dead_cause(@else_step.id)
    assert_equal "Branch not taken (Is LinkedIn on)", b.reason(@post.id)
  end

  test "the latest completed run of the condition wins" do
    condition_run(state: "completed", verdict: "then")
    condition_run(state: "completed", verdict: "else")
    assert_equal @condition.id, Workflows::Branches.for_run(@run).dead_cause(@post.id)
  end

  test "a failed or skipped later run does not replace the completed verdict" do
    condition_run(state: "completed", verdict: "then")
    condition_run(state: "failed", verdict: "else")
    condition_run(state: "skipped", verdict: "else")
    b = Workflows::Branches.for_run(@run)

    assert_nil b.dead_cause(@post.id)
    assert_equal @condition.id, b.dead_cause(@else_step.id)
  end

  test "a condition with no completed run kills both branches" do
    condition_run(state: "running", verdict: nil)
    b = Workflows::Branches.for_run(@run)

    assert_equal [ @condition.id ] * 2, [ b.dead_cause(@post.id), b.dead_cause(@else_step.id) ]
  end

  test "a completed condition without a verdict kills both branches" do
    condition_run(state: "completed", verdict: nil)
    assert_equal @condition.id, Workflows::Branches.for_run(@run).dead_cause(@post.id)
  end

  test "the rule needs no skip marks" do
    condition_run(state: "completed", verdict: "else")
    create(:step_run, workflow_run: @run, step: @post, state: "pending")
    after = @workflow.steps.create!(name: "After", kind: "agent", position: 4, depends_on_step_ids: [ @post.id ])
    WorkflowRun.where(id: @run.id).update_all(step_graph: Workflows::RunGraph.snapshot(@workflow))

    assert_equal @condition.id, Workflows::Branches.for_run(@run.reload).dead_cause(after.id)
  end

  test "a run without a frozen graph has no branch logic" do
    condition_run(state: "completed", verdict: "else")
    WorkflowRun.where(id: @run.id).update_all(step_graph: nil)

    assert_nil Workflows::Branches.for_run(@run.reload).dead_cause(@post.id)
  end

  test "a step added after enqueue is dead" do
    condition_run(state: "completed", verdict: "then")
    added = @workflow.steps.create!(name: "Added", kind: "agent", position: 9)
    b = Workflows::Branches.for_run(@run.reload)

    assert_equal added.id, b.dead_cause(added.id)
    assert_nil b.dead_cause(@post.id)
  end

  test "a step rewired after enqueue keeps its frozen edges" do
    condition_run(state: "completed", verdict: "else")
    @post.update_columns(depends_on_step_ids: [], branch_dependencies: {})

    assert_equal @condition.id, Workflows::Branches.for_run(@run.reload).dead_cause(@post.id)
  end

  test "the frozen graph wins over later edits" do
    condition_run(state: "completed", verdict: "else")
    @post.update_columns(branch_dependencies: { @condition.id.to_s => "else" })

    assert_equal @condition.id, Workflows::Branches.for_run(@run.reload).dead_cause(@post.id)
  end

  test "a verdict of another run is not read" do
    other = create(:workflow_run, project: @project, user: @user, workflow: @workflow)
    create(:step_run, workflow_run: other, step: @condition, state: "completed", branch_verdict: "then")

    assert_equal @condition.id, Workflows::Branches.for_run(@run).dead_cause(@post.id)
  end

  def raw(entries, verdicts)
    graph = entries.to_h { |key, (deps, branches, condition)| [ key, { "deps" => deps, "branches" => branches, "condition" => condition, "name" => key } ] }
    Workflows::Branches.new(graph: graph, verdicts: verdicts)
  end

  test "a branch key with leading zeros is read as the step id" do
    b = raw({ "7" => [ [], {}, true ], "8" => [ [ 7 ], { "07" => "then" }, false ], "9" => [ [ 7 ], { "07" => "else" }, false ] }, { 7 => "then" })

    assert_nil b.dead_cause(8)
    assert_equal 7, b.dead_cause(9)
  end

  test "a branch key with no matching dependency still gates the step" do
    b = raw({ "7" => [ [], {}, true ], "8" => [ [], { "7" => "then" }, false ] }, { 7 => "else" })

    assert_equal 7, b.dead_cause(8)
    assert_nil raw({ "7" => [ [], {}, true ], "8" => [ [], { "7" => "then" }, false ] }, { 7 => "then" }).dead_cause(8)
  end

  test "two keys for one condition that disagree fail closed" do
    entries = { "7" => [ [], {}, true ], "8" => [ [ 7 ], { "7" => "then", "07" => "else" }, false ] }

    assert_equal [ 7, 7 ], %w[then else].map { |verdict| raw(entries, { 7 => verdict }).dead_cause(8) }
  end

  test "an empty recorded graph is a graph, so every step is dead" do
    run = create(:workflow_run, project: @project, user: @user, workflow: @workflow, step_graph: {})

    assert_equal @post.id, Workflows::Branches.for_run(run).dead_cause(@post.id)
  end
end
