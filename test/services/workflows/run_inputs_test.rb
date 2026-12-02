# frozen_string_literal: true

require "test_helper"

class Workflows::RunInputsTest < ActiveSupport::TestCase
  INPUTS = [ { "name" => "region", "label" => "Region", "type" => "aixle/string@1", "required" => true, "default" => "EU" },
             { "name" => "since", "label" => "Since", "type" => "aixle/date@1", "required" => true },
             { "name" => "limit", "label" => "Limit", "type" => "aixle/integer@1", "required" => false, "default" => 10 } ].freeze

  test "coercion per type" do
    input = ->(type) { Workflows::RunInputs::Input.new(name: "x", label: "X", type: type, required: false, default: nil) }

    assert_equal [ 12.5, nil ], Workflows::RunInputs.coerce(input.("aixle/number@1"), "12.5")
    assert_equal [ 12, nil ], Workflows::RunInputs.coerce(input.("aixle/number@1"), "12")
    assert_equal "must be a number", Workflows::RunInputs.coerce(input.("aixle/number@1"), "abc").last
    assert_equal [ 7, nil ], Workflows::RunInputs.coerce(input.("aixle/integer@1"), "7")
    assert_equal "must be a whole number", Workflows::RunInputs.coerce(input.("aixle/integer@1"), "7.5").last
    assert_equal [ true, nil ], Workflows::RunInputs.coerce(input.("aixle/boolean@1"), "true")
    assert_equal [ false, nil ], Workflows::RunInputs.coerce(input.("aixle/boolean@1"), false)
    assert_equal "must be true or false", Workflows::RunInputs.coerce(input.("aixle/boolean@1"), "yes").last
    assert_equal [ "2026-11-28", nil ], Workflows::RunInputs.coerce(input.("aixle/date@1"), "2026-11-28")
    assert_equal "must be a date like 2026-11-28", Workflows::RunInputs.coerce(input.("aixle/date@1"), "28/11/2026").last
    assert_equal "must be a date like 2026-11-28", Workflows::RunInputs.coerce(input.("aixle/date@1"), "2026-02-31").last
    assert_equal [ "2026-11-28T09:00:00+01:00", nil ], Workflows::RunInputs.coerce(input.("aixle/datetime@1"), "2026-11-28T09:00:00+01:00")
    assert_equal "must be a date and time like 2026-11-28T09:00:00+01:00", Workflows::RunInputs.coerce(input.("aixle/datetime@1"), "tomorrow").last
    assert_equal "must be at most 4 KB", Workflows::RunInputs.coerce(input.("aixle/string@1"), "x" * 4097).last
    assert_equal "must be plain text", Workflows::RunInputs.coerce(input.("aixle/string@1"), "a‮b").last
  end

  test "a record input takes a JSON object of at most 4 KB" do
    input = Workflows::RunInputs::Input.new(name: "customer", label: "Customer", type: "aixle/record@1", required: false, default: nil)
    object = { "name" => "Acme", "tags" => [ "a", 1, true, nil ], "address" => { "city" => "Madrid" } }

    assert_equal [ object, nil ], Workflows::RunInputs.coerce(input, object)
    assert_equal [ object, nil ], Workflows::RunInputs.coerce(input, JSON.generate(object))
    assert_equal [ {}, nil ], Workflows::RunInputs.coerce(input, " {} ")
    assert_equal "must be at most 4 KB", Workflows::RunInputs.coerce(input, { "text" => "x" * 4096 }).last
    assert_equal "must be at most 4 KB", Workflows::RunInputs.coerce(input, JSON.generate("text" => "x" * 4096)).last
    assert_equal "must be at most 4 KB", Workflows::RunInputs.coerce(input, "{\"a\": [#{'1,' * 3000}1]}").last
    assert_equal({ "input" => { "customer" => object } },
                 Workflows::RunInputs.resolve(build(:workflow, config: { "inputs" => [ input.to_h.stringify_keys ] }),
                                              { "customer" => JSON.generate(object) }).context)
  end

  test "an array or text is refused" do
    input = Workflows::RunInputs::Input.new(name: "customer", label: "Customer", type: "aixle/record@1", required: false, default: nil)

    [ "[1]", "text", "42", "null", "{", '{"a": NaN}', '{"a": Infinity}', [ 1 ], 5, true, nil.to_s ].each do |raw|
      assert_equal "must be a JSON object", Workflows::RunInputs.coerce(input, raw).last, "#{raw.inspect} should be refused"
    end
  end

  test "each rule that refuses a valid object names itself" do
    input = Workflows::RunInputs::Input.new(name: "customer", label: "Customer", type: "aixle/record@1", required: false, default: nil)
    deep = '{"a": {"b": {"c": {"d": {"e": {"f": 1}}}}}}'
    refused = {
      '{"$ref": "x"}' => "keys must not start with $ or __",
      '{"a": {"__proto__": 1}}' => "keys must not start with $ or __",
      '{"id": 9007199254740992}' => "numbers above 9007199254740991 are not exact: pass them as text",
      '{"id": 1000000000000000000000}' => "numbers above 9007199254740991 are not exact: pass them as text",
      '{"id": -9007199254740992}' => "numbers above 9007199254740991 are not exact: pass them as text",
      '{"a": 1e999}' => "numbers must be finite",
      deep => "must not nest deeper than 5 levels",
      ("[" * 50) + ("]" * 50) => "must be a JSON object",
      "{\"a\": #{'[' * 50}#{']' * 50}}" => "must not nest deeper than 5 levels",
      "{\"a\": \"b\u202Ec\"}" => "must be plain text, without hidden or text-direction characters",
      "{\"a\": [[\"b\u200Bc\"]]}" => "must be plain text, without hidden or text-direction characters",
      "{\"a\": \"b\u200Ec\"}" => "must be plain text, without hidden or text-direction characters",
      "{\"a\": \"b\u2067c\"}" => "must be plain text, without hidden or text-direction characters",
      "{\"a\": \"\uFEFFc\"}" => "must be plain text, without hidden or text-direction characters",
      "{\"a\": \"b\\u0000c\"}" => "must be plain text, without hidden or text-direction characters",
      "{\"\u200Fa\": 1}" => "must be plain text, without hidden or text-direction characters",
      '{"__proto__": 1}' => "keys must not start with $ or __",
      "{\"a\u202Eb\": 1}" => "must be plain text, without hidden or text-direction characters",
      '{"a": 1, "a": 2}' => "must not repeat a key",
      { 1 => "x" } => "keys must be text",
      { "a" => Float::NAN } => "numbers must be finite",
      { "a" => Object.new } => "must hold only JSON values",
      { "a" => "bad\xFF".dup.force_encoding("UTF-8") } => "must be plain text, without hidden or text-direction characters",
      "{\"a\": \"\xFF\"}".dup.force_encoding("UTF-8") => "must be plain text, without hidden or text-direction characters"
    }
    refused.each do |raw, message|
      assert_equal message, Workflows::RunInputs.coerce(input, raw).last, "#{raw.inspect.truncate(60)} should say #{message}"
    end
    assert_equal [ { "a" => 0.0, "b" => -0.0 }, nil ], Workflows::RunInputs.coerce(input, '{"a": 1e-400, "b": -0.0}')
    assert_equal [ { "id" => 9_007_199_254_740_991 }, nil ], Workflows::RunInputs.coerce(input, '{"id": 9007199254740991}')
    assert_equal [ { "a" => { "b" => { "c" => { "d" => { "e" => 1 } } } } }, nil ],
                 Workflows::RunInputs.coerce(input, '{"a": {"b": {"c": {"d": {"e": 1}}}}}')
  end

  test "a syntax error that mentions a duplicate key is not reported as a repeated key" do
    input = Workflows::RunInputs::Input.new(name: "customer", label: "Customer", type: "aixle/record@1", required: false, default: nil)

    assert_equal "must be a JSON object", Workflows::RunInputs.coerce(input, '{"duplicate key": }').last
    assert_equal "must not repeat a key", Workflows::RunInputs.coerce(input, '{"a": {"b": 1, "b": 2}}').last
  end

  test "text over the raw cap is refused as too big before its encoding is looked at" do
    input = Workflows::RunInputs::Input.new(name: "customer", label: "Customer", type: "aixle/record@1", required: false, default: nil)
    text = "{\"a\": \"#{"\xFF" * 20_000}\"}".dup.force_encoding("UTF-8")

    assert_equal "must be at most 4 KB", Workflows::RunInputs.coerce(input, text).last
  end

  test "a default the form pretty-prints is accepted when sent back unchanged" do
    input = Workflows::RunInputs::Input.new(name: "customer", label: "Customer", type: "aixle/record@1", required: false, default: nil)
    object = { "rows" => Array.new(40) { |i| { "id" => i, "name" => "n" * 60 } } }
    compact = JSON.generate(object)
    pretty = JSON.pretty_generate(object)

    assert_operator compact.bytesize, :<=, 4096
    assert_operator pretty.bytesize, :>, 4096
    assert_equal [ object, nil ], Workflows::RunInputs.coerce(input, pretty)
    assert_equal "must be at most 4 KB", Workflows::RunInputs.coerce(input, JSON.pretty_generate("rows" => object["rows"] * 2)).last
    assert_equal "must be at most 4 KB", Workflows::RunInputs.coerce(input, "{\"a\": [#{'1,' * 9000}1]}").last
  end

  test "a Hash value over 4 KB is refused before anything walks it" do
    input = Workflows::RunInputs::Input.new(name: "customer", label: "Customer", type: "aixle/record@1", required: false, default: nil)
    big = { "$bad" => 1, "pad" => "x" * 5000 }

    assert_equal "must be at most 4 KB", Workflows::RunInputs.coerce(input, big).last
  end

  test "a record default is checked when declared" do
    row = { "name" => "customer", "label" => "Customer", "type" => "aixle/record@1", "required" => false }

    assert_empty Workflows::RunInputs.declaration_errors([ row.merge("default" => { "name" => "Acme" }) ])
    assert_empty Workflows::RunInputs.declaration_errors([ row.merge("default" => '{"name": "Acme"}') ])
    assert_equal [ "customer: the default must be a JSON object" ], Workflows::RunInputs.declaration_errors([ row.merge("default" => "[1]") ])
    assert_equal [ "customer: the default must be at most 4 KB" ],
                 Workflows::RunInputs.declaration_errors([ row.merge("default" => { "a" => "x" * 5000 }) ])
    workflow = build(:workflow, config: { "inputs" => [ row.merge("default" => '{"name": "Acme"}') ] })
    assert_equal({ "customer" => { "name" => "Acme" } }, Workflows::RunInputs.resolve(workflow, nil).context["input"])
  end

  test "a form fills values, defaults and refusals" do
    workflow = build(:workflow, config: { "inputs" => INPUTS })
    result = Workflows::RunInputs.resolve(workflow, { "since" => "2026-11-01" })

    assert_equal({ "input" => { "region" => "EU", "since" => "2026-11-01", "limit" => 10 } }, result.context)
    assert_equal [ "Since: is required", "nope: is not an input of this workflow" ],
                 Workflows::RunInputs.resolve(workflow, { "since" => "", "nope" => "1" }).errors
    assert_equal [ "since" ], Workflows::RunInputs.resolve(workflow, nil).missing.map(&:name)
    assert_equal "EU", Workflows::RunInputs.resolve(workflow, nil).context.dig("input", "region")
  end

  test "a workflow without inputs has an empty context" do
    result = Workflows::RunInputs.resolve(build(:workflow, config: {}), nil)

    assert_equal({}, result.context)
    assert_empty result.missing
    assert_empty Workflows::RunInputs.declared(build(:workflow, config: {}))
  end

  test "the missing message names the input" do
    workflow = build(:workflow, config: { "inputs" => INPUTS })
    missing = Workflows::RunInputs.resolve(workflow, nil).missing

    assert_equal "The run has no value for Since (input.since): it is required and has no default.", Workflows::RunInputs.missing_message(missing)
  end

  test "declarations are checked" do
    assert_equal [ "Region: the name must be lowercase like region" ],
                 Workflows::RunInputs.declaration_errors([ { "name" => "Region", "label" => "R", "type" => "aixle/string@1", "required" => false } ])
    assert_equal [ "since: the default must be a date like 2026-11-28" ],
                 Workflows::RunInputs.declaration_errors([ { "name" => "since", "label" => "S", "type" => "aixle/date@1", "required" => false, "default" => "x" } ])
    assert_equal [ "inputs must be a list" ], Workflows::RunInputs.declaration_errors("x")
    assert_equal [ "at most 20 inputs" ], Workflows::RunInputs.declaration_errors(Array.new(21) { |i| { "name" => "a#{i}", "label" => "A", "type" => "aixle/string@1", "required" => false } })
    twice = { "name" => "a", "label" => "A", "type" => "aixle/string@1", "required" => false }
    assert_equal [ "a: is declared twice" ], Workflows::RunInputs.declaration_errors([ twice, twice ])
    assert_match(/\Aa: type must be one of /, Workflows::RunInputs.declaration_errors([ twice.merge("type" => "aixle/file@1") ]).first)
    assert_equal [ "a: the label must be 1 to 100 characters" ], Workflows::RunInputs.declaration_errors([ twice.merge("label" => "") ])
    assert_equal [ "a: required must be true or false" ], Workflows::RunInputs.declaration_errors([ twice.merge("required" => "yes") ])
    assert_empty Workflows::RunInputs.declaration_errors(INPUTS)
  end

  test "a workflow refuses a bad declaration on save and accepts a good one" do
    workflow = build(:workflow, config: { "inputs" => [ { "name" => "Bad", "label" => "B", "type" => "aixle/string@1", "required" => false } ] })

    assert_not workflow.valid?
    assert_includes workflow.errors[:config], "inputs: Bad: the name must be lowercase like region"
    assert_predicate build(:workflow, config: { "inputs" => INPUTS }), :valid?
  end

  test "unattended defaults are coerced like a form's" do
    inputs = [ { "name" => "flag", "label" => "Flag", "type" => "aixle/boolean@1", "required" => false, "default" => "false" },
               { "name" => "n", "label" => "N", "type" => "aixle/number@1", "required" => false, "default" => "12" },
               { "name" => "i", "label" => "I", "type" => "aixle/integer@1", "required" => false, "default" => "7" },
               { "name" => "d", "label" => "D", "type" => "aixle/date@1", "required" => false, "default" => " 2026-11-28 " },
               { "name" => "t", "label" => "T", "type" => "aixle/datetime@1", "required" => false, "default" => "2026-11-28T09:00:00Z" } ]
    workflow = build(:workflow, config: { "inputs" => inputs })
    unattended = Workflows::RunInputs.resolve(workflow, nil).context
    form = Workflows::RunInputs.resolve(workflow, {}).context

    assert_equal({ "input" => { "flag" => false, "n" => 12, "i" => 7, "d" => "2026-11-28", "t" => "2026-11-28T09:00:00Z" } }, unattended)
    assert_equal form, unattended
  end

  test "a datetime without an offset is refused" do
    input = Workflows::RunInputs::Input.new(name: "x", label: "X", type: "aixle/datetime@1", required: false, default: nil)

    assert_equal "must be a date and time like 2026-11-28T09:00:00+01:00", Workflows::RunInputs.coerce(input, "2026-11-28T09:00:00").last
    assert_equal "must be a date and time like 2026-11-28T09:00:00+01:00", Workflows::RunInputs.coerce(input, "2026-11-28").last
  end

  test "numbers are plain decimals within 1e15" do
    number = Workflows::RunInputs::Input.new(name: "x", label: "X", type: "aixle/number@1", required: false, default: nil)
    integer = number.with(type: "aixle/integer@1")

    %w[0x1A 1_000 Infinity NaN].each { |text| assert_equal "must be a number", Workflows::RunInputs.coerce(number, text).last, text }
    assert_equal "must be a number", Workflows::RunInputs.coerce(number, 10**16).last
    assert_equal "must be a number", Workflows::RunInputs.coerce(number, "99999999999999999999").last
    assert_equal "must be a whole number", Workflows::RunInputs.coerce(integer, "0x1A").last
    assert_equal "must be a whole number", Workflows::RunInputs.coerce(integer, 10**30).last
    assert_equal [ -3, nil ], Workflows::RunInputs.coerce(integer, "-3")
  end
end
