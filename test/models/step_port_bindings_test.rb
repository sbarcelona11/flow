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
end
