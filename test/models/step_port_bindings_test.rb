# frozen_string_literal: true

require "test_helper"

class StepPortBindingsTest < ActiveSupport::TestCase
  test "step refuses a malformed map" do
    step = build(:step, port_bindings: { "notes" => { "literal" => 1 } })

    assert_not step.valid?
    assert_not_empty step.errors[:port_bindings]
  end

  test "a legacy step stays valid with no map" do
    step = build(:step, port_bindings: nil)

    assert step.valid?, step.errors.full_messages.to_sentence
  end

  test "an output may name a step of the same workflow, a draft key, but not a step of another workflow" do
    workflow = create(:workflow)
    mine = create(:step, workflow: workflow, position: 1)
    foreign = create(:step, workflow: create(:workflow), position: 1)
    bind = ->(ref) { { "n" => { "output" => { "step" => ref, "file" => "a.md" } } } }

    assert build(:step, workflow: workflow, position: 2, port_bindings: bind.call(mine.id)).valid?
    assert build(:step, workflow: workflow, position: 2, port_bindings: bind.call("new-4")).valid?
    step = build(:step, workflow: workflow, position: 2, port_bindings: bind.call(foreign.id))
    assert_not step.valid?
    assert_match(/not in this workflow/, step.errors[:port_bindings].to_sentence)
  end

  test "a numeric string step is stored as an integer" do
    workflow = create(:workflow)
    mine = create(:step, workflow: workflow, position: 1)
    step = create(:step, workflow: workflow, position: 2,
                         port_bindings: { "n" => { "output" => { "step" => mine.id.to_s, "file" => "a.md" } } })

    assert_equal mine.id, step.reload.port_bindings.dig("n", "output", "step")
  end

  test "an empty map is valid" do
    step = build(:step, port_bindings: {})

    assert step.valid?, step.errors.full_messages.to_sentence
  end

  test "an output may not name a soft-deleted step" do
    workflow = create(:workflow)
    gone = create(:step, workflow: workflow, position: 1)
    gone.update_column(:deleted_at, Time.current)
    step = build(:step, workflow: workflow, position: 2, port_bindings: { "n" => { "output" => { "step" => gone.id, "file" => "a.md" } } })

    assert_not step.valid?
    assert_match(/not in this workflow/, step.errors[:port_bindings].to_sentence)
  end

  INSTANCE = "3f0a9c1e-5b7d-4e21-9a64-0c8d2b1f7a55"
  MAP = { "audience" => { "literal" => "the leadership team" }, "week" => { "context" => "period.week_start" } }.freeze

  def instance_step(**attrs)
    create(:step, position: 1, instructions: "Write for {{port:audience}}.",
                  composite: { "ref" => "acme/report@1", "instance" => INSTANCE, "node" => "draft" }, port_bindings: MAP, **attrs)
  end

  test "a step that leaves its instance writes the bound ports into its text and drops the map" do
    step = instance_step
    step.sub_steps.create!(name: "Check", instructions: "Check for {{port:audience}}", position: 1)

    step.update!(composite: nil)

    assert_equal "Write for the leadership team.", step.reload.instructions
    assert_nil step.port_bindings
    assert_equal "Check for the leadership team", step.sub_steps.sole.instructions
  end

  test "a step moved to another instance with an empty map keeps what the old map said" do
    step = instance_step

    step.update!(composite: { "ref" => "acme/other@1", "instance" => SecureRandom.uuid, "node" => "x" }, port_bindings: {})

    assert_equal "Write for the leadership team.", step.reload.instructions
    assert_equal({}, step.port_bindings)
  end

  test "a port unbound inside the same instance stays a token" do
    step = instance_step

    step.update!(port_bindings: {})

    assert_equal "Write for {{port:audience}}.", step.reload.instructions
  end

  test "leaving the instance refuses a context binding that agent text cannot hold" do
    step = instance_step(instructions: "Week of {{port:week}}")

    assert_not step.update(composite: nil)
    assert_match(/period\.week_start/, step.errors[:port_bindings].to_sentence)
    assert_equal "Week of {{port:week}}", step.reload.instructions
  end

  test "leaving the instance writes a context binding into an action argument as a context token" do
    step = instance_step
    step.update_columns(kind: "action", instructions: nil,
                        kind_config: { "target" => "rest_operation", "arguments" => { "since" => "{{port:week}}", "to" => "{{port:audience}}" } })
    step.assign_attributes(composite: nil)
    step.valid?

    assert_equal({ "since" => "{{context:period.week_start}}", "to" => "the leadership team" }, step.kind_config["arguments"])
    assert_nil step.port_bindings
  end

  test "a map cleared while the step keeps its block writes the ports into the text" do
    step = instance_step
    step.sub_steps.create!(name: "Check", instructions: "Check {{port:audience}}", position: 1)

    step.update!(port_bindings: nil)

    assert_equal "Write for the leadership team.", step.reload.instructions
    assert_nil step.port_bindings
    assert_equal "Check the leadership team", step.sub_steps.sole.instructions
  end

  test "a map cleared while the step keeps its block is refused for a context binding in agent text" do
    step = instance_step(instructions: "Week of {{port:week}}")

    assert_not step.update(port_bindings: nil)
    assert_match(/period\.week_start/, step.errors[:port_bindings].to_sentence)
  end
end
