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

  test "an empty map is valid" do
    step = build(:step, port_bindings: {})

    assert step.valid?, step.errors.full_messages.to_sentence
  end
end
