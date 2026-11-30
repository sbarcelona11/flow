# frozen_string_literal: true

require "test_helper"

class StepBranchDependenciesTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @project = create(:project, company: @company, owner: create(:user, company: @company))
    @workflow = create(:workflow, scope: @project)
    @condition = condition_step("Is it on")
    @plain = create(:step, workflow: @workflow, name: "Plain", position: 9)
  end

  def enabled(logic: true, &)
    with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, logic, company: @company, &)
    end
  end

  def condition_step(name)
    enabled do
      @workflow.steps.create!(name: name, kind: "action", agent: nil,
                              kind_config: { "target" => "condition", "expression" => "a", "arguments" => { "a" => "{{context:a}}" } })
    end
  end

  def dependent(depends_on:, branches:)
    @workflow.steps.new(name: "After", depends_on_step_ids: depends_on, branch_dependencies: branches)
  end

  def messages(step, **flags)
    enabled(**flags) { step.valid? }
    step.errors.full_messages
  end

  test "a branch edge needs a dependency" do
    step = dependent(depends_on: [], branches: { @condition.id.to_s => "then" })

    assert_includes messages(step), "A branch edge needs the step to run after Is it on."
    assert step.errors.of_kind?(:base, :branch_edge_without_dependency)

    ok = dependent(depends_on: [ @condition.id ], branches: { @condition.id.to_s => "then" })
    assert_empty messages(ok)
  end

  test "a branch edge key is a step id" do
    step = dependent(depends_on: [ @condition.id ], branches: { "new-1" => "then" })

    assert_includes messages(step), "A branch edge needs the step to run after new-1."
  end

  test "values are then or else" do
    step = dependent(depends_on: [ @condition.id ], branches: { @condition.id.to_s => "maybe" })

    assert_includes messages(step), "A branch is then or else."
    assert_empty messages(dependent(depends_on: [ @condition.id ], branches: { @condition.id.to_s => "else" }))
  end

  test "a branch map is an object of at most 20 edges" do
    assert_includes messages(dependent(depends_on: [ @condition.id ], branches: [ "then" ])), "Branch edges must be an object of step id to then or else."

    many = (1..21).to_h { |n| [ n.to_s, "then" ] }
    assert_includes messages(dependent(depends_on: (1..21).to_a, branches: many)), "A step takes at most 20 branch edges."
  end

  test "an empty map is stored as none and keys are strings" do
    step = dependent(depends_on: [ @condition.id ], branches: {})
    enabled { step.valid? }
    assert_nil step.branch_dependencies

    keyed = dependent(depends_on: [ @condition.id ], branches: { @condition.id => :then })
    enabled { keyed.valid? }
    assert_equal({ @condition.id.to_s => "then" }, keyed.branch_dependencies)
  end

  test "a key with leading zeros is stored as the step id" do
    step = dependent(depends_on: [ @condition.id ], branches: { "0#{@condition.id}" => "then" })

    assert_empty messages(step)
    assert_equal({ @condition.id.to_s => "then" }, step.branch_dependencies)
  end

  test "two keys naming one condition are refused" do
    step = dependent(depends_on: [ @condition.id ], branches: { @condition.id.to_s => "then", "0#{@condition.id}" => "else" })

    assert_includes messages(step), "A step has one branch edge from each Condition."
  end

  test "a branch edge needs the logic flag" do
    step = dependent(depends_on: [ @condition.id ], branches: { @condition.id.to_s => "then" })

    assert_includes messages(step, logic: false), "Logic nodes are not enabled for this company."
  end

  test "only a condition has branches" do
    other = @workflow.steps.create!(name: "Not a condition", kind: "agent", depends_on_step_ids: [ @plain.id ])
    enabled { other.update!(depends_on_step_ids: [ @plain.id ], branch_dependencies: { @plain.id.to_s => "then" }) }

    error = assert_raises(ActiveRecord::RecordInvalid) { Workflows::BranchCheck.verify!(@workflow) }
    assert_equal other, error.record
    assert error.record.errors.of_kind?(:base, :branch_from_non_condition)
    assert_includes error.message, "Only a Condition has then and else branches."
  end

  test "a non-condition action has no branches either" do
    transform = enabled do
      @workflow.steps.create!(name: "Shape", kind: "action", agent: nil,
                              kind_config: { "target" => "transform", "expression" => "a", "arguments" => { "a" => "{{context:a}}" } })
    end
    enabled { @workflow.steps.create!(name: "After", kind: "agent", depends_on_step_ids: [ transform.id ], branch_dependencies: { transform.id.to_s => "then" }) }

    assert_raises(ActiveRecord::RecordInvalid) { Workflows::BranchCheck.verify!(@workflow) }
  end

  test "a workflow whose branches all come from conditions passes" do
    enabled { @workflow.steps.create!(name: "On then", kind: "agent", depends_on_step_ids: [ @condition.id ], branch_dependencies: { @condition.id.to_s => "then" }) }

    assert_nil Workflows::BranchCheck.verify!(@workflow)
  end

  test "Versions refuses a save that leaves a branch edge on a non-condition" do
    enabled do
      assert_raises(ActiveRecord::RecordInvalid) do
        Versions.save!(@workflow, actor: Versions::Actor.system) do
          @workflow.steps.create!(name: "Bad", kind: "agent", depends_on_step_ids: [ @plain.id ], branch_dependencies: { @plain.id.to_s => "else" })
        end
      end
    end
    assert_nil @workflow.steps.find_by(name: "Bad")
  end
end
