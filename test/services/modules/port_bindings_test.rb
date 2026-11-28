# frozen_string_literal: true

require "test_helper"

class Modules::PortBindingsTest < ActiveSupport::TestCase
  test "a valid map has no errors" do
    map = { "updates" => { "output" => { "step" => 45, "file" => "result.json" }, "creates_dependency" => true },
            "audience" => { "literal" => "the leadership team" }, "period" => { "context" => "period.week_start" } }
    assert_equal [], Modules::PortBindings.errors(map)
    assert_equal [], Modules::PortBindings.errors({})
    assert_equal [], Modules::PortBindings.errors(nil)
  end

  test "literal with a token is refused" do
    %w[{{config_item:3}} {{output:4:a.md}} {{context:fired_at}} {{port:other}}].each do |text|
      refute_empty Modules::PortBindings.errors({ "notes" => { "literal" => "see #{text}" } }), text
    end
  end

  test "shape errors name the port" do
    assert_match(/notes/, Modules::PortBindings.errors({ "notes" => { "literal" => "a", "context" => "b" } }).first)
    refute_empty Modules::PortBindings.errors([])
    refute_empty Modules::PortBindings.errors({ "Bad Name" => { "literal" => "a" } })
    refute_empty Modules::PortBindings.errors({ "notes" => { "literal" => "x" * 4097 } })
    refute_empty Modules::PortBindings.errors({ "notes" => { "literal" => 1 } })
    refute_empty Modules::PortBindings.errors({ "notes" => { "literal" => "a\u0000b" } })
    refute_empty Modules::PortBindings.errors({ "notes" => { "context" => "Not.Valid" } })
    refute_empty Modules::PortBindings.errors({ "notes" => { "literal" => "a", "creates_dependency" => true } })
    refute_empty Modules::PortBindings.errors({ "notes" => { "output" => { "step" => 1, "file" => "a.md" }, "creates_dependency" => "yes" } })
    refute_empty Modules::PortBindings.errors({ "notes" => { "output" => { "step" => "x", "file" => "a.md" } } })
    refute_empty Modules::PortBindings.errors({ "notes" => { "output" => { "step" => 1, "file" => "../a.md" } } })
    refute_empty Modules::PortBindings.errors({ "notes" => { "output" => { "step" => 1, "file" => "a.md", "extra" => 1 } } })
    refute_empty Modules::PortBindings.errors({ "notes" => {} })
    refute_empty Modules::PortBindings.errors({ "notes" => "text" })
    many = (1..21).to_h { |i| [ "p#{i}", { "output" => { "step" => i, "file" => "a.md" } } ] }
    refute_empty Modules::PortBindings.errors(many)
    too_many_ports = (1..65).to_h { |i| [ "p#{i}", { "literal" => "a" } ] }
    refute_empty Modules::PortBindings.errors(too_many_ports)
  end

  test "output step refs lists the steps the outputs read" do
    map = { "a" => { "output" => { "step" => "new-2", "file" => "x.md" } }, "b" => { "literal" => "t" },
            "c" => { "output" => { "step" => 7, "file" => "y.md" } } }
    assert_equal [ "new-2", 7 ], Modules::PortBindings.output_step_refs(map)
    assert_equal [], Modules::PortBindings.output_step_refs(nil)
  end

  test "remap changes only output steps and keeps nil and empty" do
    map = { "a" => { "output" => { "step" => "new-2", "file" => "x.md" } }, "b" => { "literal" => "t" } }
    assert_equal({ "a" => { "output" => { "step" => 9, "file" => "x.md" } }, "b" => { "literal" => "t" } },
                 Modules::PortBindings.remap(map) { |ref| ref == "new-2" ? 9 : ref })
    assert_nil Modules::PortBindings.remap(nil) { 1 }
    assert_equal({}, Modules::PortBindings.remap({}) { 1 })
  end

  test "verify! refuses instance members whose maps differ, a NULL and a map included" do
    workflow = create(:workflow)
    instance = SecureRandom.uuid
    composite = { "ref" => "acme/block@1", "instance" => instance }
    map = { "notes" => { "literal" => "a" } }
    first = create(:step, workflow: workflow, position: 1, composite: composite.merge("node" => "one"), port_bindings: map)
    second = create(:step, workflow: workflow, position: 2, composite: composite.merge("node" => "two"), port_bindings: map)
    create(:step, workflow: workflow, position: 3)

    assert_nil Modules::PortBindings.verify!(workflow)

    second.update!(port_bindings: {})
    error = assert_raises(ActiveRecord::RecordInvalid) { Modules::PortBindings.verify!(workflow) }
    assert_match(/steps of one block must share the same port bindings/, error.message)

    second.update!(port_bindings: nil)
    assert_raises(ActiveRecord::RecordInvalid) { Modules::PortBindings.verify!(workflow) }

    second.update!(port_bindings: map)
    first.soft_delete!
    second.update!(port_bindings: nil)
    assert_nil Modules::PortBindings.verify!(workflow)
  end
end
