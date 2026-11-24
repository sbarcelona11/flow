# frozen_string_literal: true

require "test_helper"

class Budgets::EstimateTest < ActiveSupport::TestCase
  test "unit cost times the rounded-up quantity, else the flat cost, never below the block's" do
    op = operation(cost_cents: 50, unit_cost_cents: 10, quantity_path: "body.duration_seconds")
    assert_equal 80, cents(op, 7.2)
    assert_equal 80, cents(op, "8")
    assert_equal 90, cents(op, "8.1")
    [ nil, -3, "ten", "-2", "1e3", Float::INFINITY, Float::NAN, true, [ 1 ], { "a" => 1 } ].each do |bad|
      assert_equal 50, cents(op, bad), bad.inspect
    end
    assert_equal 50, Budgets::Estimate.cents(operation: op, arguments: {}, block_cents: nil)
    assert_equal 120, cents(op, 1, block_cents: 120)
  end

  test "an unreadable quantity on a unit-priced operation with no flat cost is estimated at one unit" do
    op = operation(unit_cost_cents: 10, quantity_path: "body.duration_seconds")
    [ nil, "1e3", "8 ", "ten", -3, true ].each { |bad| assert_equal 10, cents(op, bad), bad.inspect }
    assert_equal 10, Budgets::Estimate.cents(operation: op, arguments: {}, block_cents: nil)
    assert_equal 40, cents(op, "x", block_cents: 40)
  end

  test "a flat cost above one unit stays the floor of an unreadable quantity" do
    op = operation(cost_cents: 50, unit_cost_cents: 10, quantity_path: "body.duration_seconds")
    assert_equal 50, cents(op, nil)
    assert_equal 10, cents(operation(cost_cents: 5, unit_cost_cents: 10, quantity_path: "body.n"), nil)
  end

  test "a quantity of zero is a free call, not a missing one" do
    assert_equal 0, cents(operation(cost_cents: 50, unit_cost_cents: 10, quantity_path: "body.duration_seconds"), 0)
    assert_equal 0, cents(operation(unit_cost_cents: 10, quantity_path: "body.duration_seconds"), 0)
  end

  test "a huge quantity is clamped to the cap and never falls back to the flat cost" do
    op = operation(cost_cents: 50, unit_cost_cents: 10, quantity_path: "body.duration_seconds")
    [ 10**30, 1e300, "9" * 400 ].each do |huge|
      assert_equal Budgets::MAX_CENTS, cents(op, huge), huge.to_s[0, 20]
    end
  end

  test "an operation without a unit cost or a path keeps its flat cost" do
    assert_equal 50, cents(operation(cost_cents: 50), 9)
    assert_equal 50, cents(operation(cost_cents: 50, unit_cost_cents: 10), 9)
    assert_nil cents(operation, 9)
    assert_equal 30, cents(operation, 9, block_cents: 30)
  end

  test "the path reaches into objects and arrays" do
    op = operation(unit_cost_cents: 2, quantity_path: "body.clips.1.seconds")
    arguments = { "body" => { "clips" => [ { "seconds" => 1 }, { "seconds" => 3 } ] } }
    assert_equal 6, Budgets::Estimate.cents(operation: op, arguments: arguments, block_cents: nil)
  end

  private

  def cents(operation, quantity, block_cents: nil)
    Budgets::Estimate.cents(operation: operation, arguments: { "body" => { "duration_seconds" => quantity } },
                            block_cents: block_cents)
  end

  def operation(**attributes)
    Connectors::Operation.new(key: "1", name: "generate", description: nil, input_schema: {}, output_schema: nil,
                              base_effect: "write", drifted: false, **attributes)
  end
end
