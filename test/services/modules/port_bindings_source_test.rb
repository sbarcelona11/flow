# frozen_string_literal: true

require "test_helper"

module Modules
  class PortBindingsSourceTest < ActiveSupport::TestCase
    test "source_from reads a whole output string, a whole context string, and treats the rest as a literal" do
      assert_equal({ "output" => { "step" => 12, "file" => "a.md" } }, PortBindings.source_from("{{output:12:a.md}}"))
      assert_equal({ "output" => { "step" => "new-3", "file" => "a.md" } }, PortBindings.source_from("{{output:new-3:a.md}}"))
      assert_equal({ "context" => "period.week_start" }, PortBindings.source_from("{{context:period.week_start}}"))
      assert_equal({ "literal" => "see {{output:12:a.md}}" }, PortBindings.source_from("see {{output:12:a.md}}"))
      assert_equal({ "literal" => "plain" }, PortBindings.source_from("plain"))
    end

    test "source_from stringifies a hash" do
      assert_equal({ "context" => "period.day" }, PortBindings.source_from({ context: "period.day" }))
      assert_equal({ "output" => { "step" => 3, "file" => "a.md" } }, PortBindings.source_from({ output: { step: 3, file: "a.md" } }))
    end

    test "materialize writes tokens for output and context, the text for a literal" do
      map = { "a" => { "output" => { "step" => 5, "file" => "r.json" } }, "b" => { "context" => "period.day" }, "c" => { "literal" => "hi" } }

      assert_equal "{{output:5:r.json}} {{context:period.day}} hi", PortBindings.materialize("{{port:a}} {{port:b}} {{port:c}}", map, whole: false)
    end

    test "materialize empties an unbound whole port and names an unbound inline one" do
      assert_equal "", PortBindings.materialize("{{port:x}}", {}, whole: true)
      assert_equal "Hi x", PortBindings.materialize("Hi {{port:x}}", {}, whole: false)
    end
  end
end
