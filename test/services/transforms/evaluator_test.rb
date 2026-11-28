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

  def bomb(levels) = "a[]#{'.[@,@,@,@,@,@,@,@,@,@][]' * levels}"

  test "an exponential flatten is refused before it is built" do
    meter = Transforms::Meter.new
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    assert_equal "The result is over 10 MB.", run_expr(bomb(9), { "a" => [ 0 ] }, meter: meter).error
    assert_operator meter.elements, :>, 500_000
    assert_operator meter.elements, :<=, Transforms::Meter::MAX_ELEMENTS
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
  end

  test "copies that each pass the per-call check are refused while they are built" do
    meter = Transforms::Meter.new
    expression = "[@,@,@,@,@,@,@,@,@,@][].[@,@,@,@,@,@,@,@,@,@][][].to_string(@)"

    assert_equal "The result is over 10 MB.", run_expr(expression, { "s" => "x" * 900_000 }, meter: meter).error
    assert_operator meter.bytes, :>, 0
    assert_operator meter.bytes, :<, 60.megabytes
  end

  test "empty containers are charged too" do
    meter = Transforms::Meter.new
    meter.charge_result([])
    meter.charge_result({})
    meter.charge_result({ "a" => 1, "b" => 2 })

    assert_equal 1 + 1 + (1 + (2 * Transforms::Meter::HASH_ENTRY_WEIGHT)), meter.elements
  end

  test "a bomb of empty containers is refused after about two million of them" do
    passes = Array.new(12) { "l[].keys(`{}`)" }.join(", ")
    allocated = GC.stat(:total_allocated_objects)

    result = run_expr("[#{passes}]", { "l" => Array.new(200_000, 0) })

    assert_equal "The result is over 10 MB.", result.error
    assert_operator GC.stat(:total_allocated_objects) - allocated, :<, 6_000_000
  end

  test "many copies of a large hash are refused early" do
    hash = (1..60_000).to_h { |i| [ "k#{i}", 1 ] }
    meter = Transforms::Meter.new

    result = run_expr("[@,@,@,@,@,@,@,@,@,@][].[@,@,@,@,@,@,@,@,@,@][][].merge(@)", hash, meter: meter)

    assert_equal "The result is over 10 MB.", result.error
    assert_operator meter.elements, :<=, 2_000_000
    assert_operator meter.elements, :>, 1_000_000
  end

  test "copies made by a wildcard projection are charged" do
    copies = Array.new(12) { "l[*]" }.join(", ")

    meter = Transforms::Meter.new

    assert_equal "The result is over 10 MB.", run_expr("[#{copies}]", { "l" => Array.new(200_000, 0) }, format: "text", meter: meter).error
    assert_operator meter.elements, :>, 1_000_000
  end

  test "copies made by an object wildcard are charged" do
    copies = Array.new(40) { "h.*" }.join(", ")
    hash = (1..60_000).to_h { |i| [ "k#{i}", 1 ] }

    meter = Transforms::Meter.new

    assert_equal "The result is over 10 MB.", run_expr("[#{copies}]", { "h" => hash }, format: "text", meter: meter).error
    assert_operator meter.elements, :>, 1_000_000
  end

  test "the charging hook runs before the fast projectors" do
    [ JMESPath::Nodes::FastArrayProjection, JMESPath::Nodes::FastObjectProjection ].each do |node|
      assert_equal TransformMetering::Charged, node.instance_method(:visit).owner
    end
    assert_equal TransformMetering::Flattened, JMESPath::Nodes::Flatten.instance_method(:visit).owner
  end

  test "installing the hooks again changes nothing" do
    before = Transforms::Meter.new
    run_expr("a[].[@,@][]", { "a" => [ 0 ] }, meter: before)
    TransformMetering.install!
    TransformMetering.install!
    Transforms::Functions.register!
    after = Transforms::Meter.new

    assert_equal [ 0, 0 ], run_expr("a[].[@,@][]", { "a" => [ 0 ] }, meter: after).value
    assert_equal before.elements, after.elements
    assert_equal [ 1, 1 ], JMESPath.search("[a, a][]", { "a" => 1 })
    TransformMetering::CHARGED.each do |node|
      assert_equal 1, node.ancestors.take_while { |mod| mod != node }.count(TransformMetering::Charged), node.name
    end
  end

  test "a large but legal expression still passes" do
    rows = Array.new(20_000) { |i| { "n" => i } }
    meter = Transforms::Meter.new

    assert_equal 19_994, run_expr("rows[?n > `5`].n | length(@)", { "rows" => rows }, meter: meter).value
    assert_equal 20_000, run_expr("length(sort_by(rows, &n))", { "rows" => rows }).value
    assert_operator meter.elements, :<, Transforms::Meter::MAX_ELEMENTS
  end

  test "the same expression outside an evaluation is not metered" do
    assert_equal 10_000_000, JMESPath.search(bomb(7), { "a" => [ 0 ] }).size
  end

  test "a result the JSON writer cannot encode fails the step" do
    assert_match(/\AThe expression failed: /, run_expr("x", { "x" => Float::INFINITY }).error)
    assert_match(/\AThe expression failed: /, run_expr("diff(x, x)", { "x" => Float::INFINITY }).error)
    assert_match(/\AThe expression failed: /, run_expr("[x]", { "x" => Float::INFINITY }).error)
    assert_match(/\AThe expression failed: /, run_expr("[x]", { "x" => Float::NAN }, format: "text").error)
  end

  test "a result over 10 MB once pretty-printed is refused" do
    expression = "[#{Array.new(100, 'a').join(',')}][]"
    value = JMESPath.search(expression, { "a" => Array.new(8_000) { [ 0 ] } })
    assert_not Transforms::Size.over?(value, Step::ACTION_OUTPUT_MAX_BYTES), "the estimate must pass so the pretty-printed check is what refuses"
    assert_operator JSON.pretty_generate(value).bytesize, :>, Step::ACTION_OUTPUT_MAX_BYTES

    assert_equal "The result is over 10 MB.", run_expr(expression, { "a" => Array.new(8_000) { [ 0 ] } }).error
  end

  test "a slow expression stops at the deadline" do
    rows = Array.new(30_000) { |i| { "n" => (i * 7919) % 30_000 } }
    sorts = Array.new(25) { "sort_by(rows, &n)" }.join(", ")

    assert_equal "The expression took longer than 0.01 seconds.", run_expr("[#{sorts}]", { "rows" => rows }, timeout_seconds: 0.01).error
    assert_nil Thread.current[Transforms::Evaluator::BUDGET]
    assert_nil Thread.current[Transforms::Meter::KEY]
  end

  test "format_date refuses an over-long string as a date problem" do
    assert_equal "The expression failed: format_date expects an ISO 8601 date or time.", run_expr("format_date(s, '%Y')", { "s" => "1" * 200 }).error
  end
end
