# frozen_string_literal: true

require "test_helper"

# A send or irreversible action may never run after both branches of a condition, and each branch it sits behind
# needs its own approval (or an approval that comes before the condition).
class Actions::GovernanceBranchesTest < ActiveSupport::TestCase
  SEARCH_SCHEMA = { "type" => "object", "properties" => { "query" => { "type" => "string" } }, "required" => [ "query" ] }.freeze

  setup do
    @company = create(:company)
    @project = create(:project, company: @company, owner: create(:user, company: @company))
    @workflow = create(:workflow, scope: @project)
    @server = create(:mcp_server, :with_tool_schemas, scope: @project, snapshot_tools: [
      { "name" => "search", "input_schema" => SEARCH_SCHEMA, "annotations" => { "readOnlyHint" => true } }
    ])
    @c = condition("Is LinkedIn on")
    @then_work = step("Then work", deps: [ @c ], branch: { @c => "then" })
    @else_work = step("Else work", deps: [ @c ], branch: { @c => "else" })
    @then_approval = approval("Then approval", deps: [ @then_work ])
    @else_approval = approval("Else approval", deps: [ @else_work ])
  end

  def enabled(&)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company, &) }
  end

  def edges(deps, branch)
    { depends_on_step_ids: deps.map(&:id), branch_dependencies: branch&.to_h { |step, verdict| [ step.id.to_s, verdict ] } }
  end

  def condition(name, deps: [], branch: nil)
    enabled do
      @workflow.steps.create!(name: name, kind: "action", agent: nil, **edges(deps, branch),
                              kind_config: { "target" => "condition", "expression" => "a", "arguments" => { "a" => "{{context:a}}" } })
    end
  end

  def step(name, deps: [], branch: nil)
    enabled { @workflow.steps.create!(name: name, kind: "agent", **edges(deps, branch)) }
  end

  def approval(name, deps: [], branch: nil)
    enabled do
      @workflow.steps.create!(name: name, kind: "approval", agent: nil, kind_config: { "timeout_seconds" => 3600 }, **edges(deps, branch))
    end
  end

  def action(name, deps:, branch: nil, effect: "send")
    enabled do
      @workflow.steps.create!(name: name, kind: "action", agent: nil, **edges(deps, branch),
                              kind_config: { "target" => "mcp_tool", "mcp_server_id" => @server.id, "tool" => "search",
                                             "arguments" => { "query" => "x" }, "effect" => effect })
    end
  end

  def refusal
    error = assert_raises(ActiveRecord::RecordInvalid) { Actions::Governance.verify!(@workflow) }
    error.record
  end

  JOIN = "A send action can't run after both branches of Is LinkedIn on: put it on one branch, after its own approval."
  SAME = "A send action and its approval must be on the same branch of Is LinkedIn on, or the approval must come before it."

  test "a send after both branches is refused" do
    action("Send", deps: [ @then_approval, @else_approval ])

    record = refusal

    assert_includes record.errors[:base], JOIN
    assert record.errors.of_kind?(:base, :send_on_join)
  end

  test "an irreversible action after both branches is refused with its own name" do
    action("Delete", deps: [ @then_approval, @else_approval ], effect: "irreversible")

    assert_includes refusal.errors[:base], JOIN.sub("A send action", "An irreversible action")
  end

  test "a send reached through a join by a longer path is refused" do
    join = step("Join", deps: [ @then_work, @else_work ])
    gate = approval("Gate", deps: [ join ])
    middle = step("Middle", deps: [ gate ])
    action("Send", deps: [ gate, middle ])

    assert_includes refusal.errors[:base], JOIN
  end

  test "a send behind an approval that follows a join is refused" do
    join = step("Join", deps: [ @then_work, @else_work ])
    action("Send", deps: [ approval("Gate", deps: [ join ]) ])

    assert_includes refusal.errors[:base], JOIN
  end

  test "a send on one branch after its own approval saves" do
    action("Send", deps: [ @then_approval ])

    assert_nil Actions::Governance.verify!(@workflow)
  end

  test "a send directly on a branch edge after an approval on the same branch saves" do
    gate = approval("Gate", deps: [ @c ], branch: { @c => "then" })
    action("Send", deps: [ gate, @c ], branch: { @c => "then" })

    assert_nil Actions::Governance.verify!(@workflow)
  end

  test "an approval outside the branch does not cover the send" do
    action("Send", deps: [ approval("Unrelated"), @then_work ])

    record = refusal

    assert_includes record.errors[:base], SAME
    assert record.errors.of_kind?(:base, :send_approval_branch)
  end

  test "an approval before the condition covers a send on a branch" do
    early = approval("Early")
    gated = condition("Gated condition", deps: [ early ])
    on_then = step("Then of gated", deps: [ gated ], branch: { gated => "then" })
    action("Send", deps: [ early, on_then ])

    assert_nil Actions::Governance.verify!(@workflow)
  end

  test "an approval on the other branch makes a send on the first one a join" do
    action("Send", deps: [ @else_approval, @then_work ])

    assert_includes refusal.errors[:base], JOIN
  end

  test "an approval before the condition covers a send reaching both branches only by being a join, which stays refused" do
    early = approval("Early")
    gated = condition("Gated condition", deps: [ early ])
    on_then = step("Then of gated", deps: [ gated ], branch: { gated => "then" })
    on_else = step("Else of gated", deps: [ gated ], branch: { gated => "else" })
    action("Send", deps: [ early, on_then, on_else ])

    assert_includes refusal.errors[:base].first, "can't run after both branches of Gated condition"
  end

  test "nested conditions need the approval on the inner branch too" do
    inner = condition("Inner", deps: [ @then_work ])
    inner_then = step("Inner then", deps: [ inner ], branch: { inner => "then" })
    outer_only = approval("Outer approval", deps: [ @then_work ])
    action("Send", deps: [ outer_only, inner_then ])

    assert_includes refusal.errors[:base], "A send action and its approval must be on the same branch of Inner, or the approval must come before it."
  end

  test "nested conditions with an approval on the inner branch save" do
    inner = condition("Inner", deps: [ @then_work ])
    inner_then = step("Inner then", deps: [ inner ], branch: { inner => "then" })
    action("Send", deps: [ approval("Inner approval", deps: [ inner_then ]) ])

    assert_nil Actions::Governance.verify!(@workflow)
  end

  test "an action that is not a send is unaffected by a join" do
    action("Write", deps: [ @then_work, @else_work ], effect: "write")
    action("Read", deps: [ @then_work, @else_work ], effect: "read")

    assert_nil Actions::Governance.verify!(@workflow)
  end

  test "a workflow without conditions is unchanged" do
    wf = create(:workflow, scope: @project)
    gate = enabled { wf.steps.create!(name: "Gate", kind: "approval", agent: nil, kind_config: { "timeout_seconds" => 3600 }) }
    enabled do
      wf.steps.create!(name: "Send", kind: "action", agent: nil, depends_on_step_ids: [ gate.id ],
                       kind_config: { "target" => "mcp_tool", "mcp_server_id" => @server.id, "tool" => "search",
                                      "arguments" => { "query" => "x" }, "effect" => "send" })
    end

    assert_nil Actions::Governance.verify!(wf)
  end

  test "the original approval rule still comes first" do
    action("Send", deps: [ @then_work ])

    assert_equal [ "A send action must run after an approval step that stops the run when no one approves." ], refusal.errors.full_messages
  end
end
