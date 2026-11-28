# frozen_string_literal: true

require "test_helper"

class Transforms::EvaluatorTest < ActiveSupport::TestCase
  ROWS = [ { "region" => "EU", "amount" => 10 }, { "region" => "US", "amount" => 5 }, { "region" => "EU", "amount" => 20 } ].freeze

  def run_expr(expression, inputs, format: "json", **opts) = Transforms::Evaluator.call(expression: expression, inputs: inputs, format: format, **opts)

  test "golden expressions" do
    assert_equal 30, run_expr("rows[?region=='EU'].amount | sum(@)", { "rows" => ROWS }).value
    assert_in_delta 11.67, run_expr("round(avg(rows[].amount), `2`)", { "rows" => ROWS }).value
    assert_equal 3, run_expr("round(`2.5`, `0`)", {}).value
    assert_equal 6, run_expr("diff(`10`, `4`)", {}).value
    assert_in_delta 25.0, run_expr("pct_change(`200`, `250`)", {}).value
    assert_nil run_expr("pct_change(`0`, `5`)", {}).value
    assert_equal "23 November 2026", run_expr("format_date('2026-11-23', '%d %B %Y')", {}).value
    assert_equal "EU, US, EU", run_expr("join(', ', rows[].region)", { "rows" => ROWS }, format: "text").value
    assert_equal "35", run_expr("sum(rows[].amount)", { "rows" => ROWS }, format: "text").value
  end

  test "a text result that is not a string is its JSON" do
    assert_equal '{"a":1}', run_expr("{a: `1`}", {}, format: "text").value
  end

  test "errors say what is wrong" do
    assert_match(/\AThe expression can't be read at character 5: /, run_expr("foo bar", {}).error)
    assert_match(/\AThe expression can't be read at character \d+: unknown function env\(\)/, run_expr("env('HOME')", {}).error)
    assert_equal "The expression failed: format_date can't use %s.", run_expr("format_date('2026-11-23', '%s')", {}).error
    assert_equal "The expression must be at most 4 KB.", run_expr("a" * 4097, {}).error
    assert_equal "The expression must have at most 256 parts.", run_expr(([ "a" ] * 129).join("."), {}).error
    assert_equal "The inputs are over 1 MB together.", run_expr("@", { "a" => "x" * 1.megabyte }).error
  end

  test "hostile input stays data" do
    inputs = { "text" => "{{context:secret}}", "expr" => "@", "tick" => "`1`" }
    assert_equal inputs, run_expr("@", inputs).value
    assert_equal %w[expr text tick], run_expr("sort(keys(@))", inputs).value
  end

  test "an amplifying expression is refused before it allocates" do
    big = "x" * 1_000_000
    assert_equal "The result is over 10 MB.", run_expr("join('', [s,s,s,s,s,s,s,s,s,s,s])", { "s" => big }).error
    assert_equal "The result is over 10 MB.", run_expr("to_string([@,@,@,@,@,@,@,@,@,@,@])", { "s" => big }).error
    assert_equal "The result is over 10 MB.", run_expr("[s,s,s,s,s,s,s,s,s,s,s]", { "s" => big }).error
  end

  test "the amplification budget is only set during an evaluation" do
    run_expr("to_string(@)", { "a" => 1 })
    assert_nil Thread.current[Transforms::Evaluator::BUDGET]

    big = "x" * 6_000_000
    assert_equal 12_000_000, JMESPath.search("join('', [a, a])", { "a" => big }).bytesize
    assert_equal 12_000_007, JMESPath.search("to_string([a, a])", { "a" => big }).bytesize
  end

  test "a slow expression stops at the deadline" do
    rows = Array.new(30_000) { |i| { "n" => (i * 7919) % 30_000 } }
    sorts = Array.new(25) { "sort_by(rows, &n)" }.join(", ")

    assert_equal "The expression took longer than 0.01 seconds.", run_expr("[#{sorts}]", { "rows" => rows }, timeout_seconds: 0.01).error
    assert_nil Thread.current[Transforms::Evaluator::BUDGET]
  end
end
