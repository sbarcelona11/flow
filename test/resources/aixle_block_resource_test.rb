# frozen_string_literal: true

require "test_helper"

class AixleBlockResourceTest < ActiveSupport::TestCase
  test "aixle blocks expose composite ports with consumers" do
    manifest = Modules::BuiltinBlocks.find("aixle/weekly-status-report@1")

    composite = AixleBlockResource.new(manifest).to_h.deep_stringify_keys["composite"]

    assert_equal [ "write" ], composite["ports"]["in"]["updates"]["consumers"]
    assert_equal({ "type" => "aixle/file@1", "step" => "write", "output" => "status-report.md" },
                 composite["ports"]["out"]["report"])
  end

  test "a manifest with only in ports still summarises" do
    manifest = Modules::Manifest.new("ports" => { "in" => { "x" => { "type" => "aixle/string@1" } } },
                                     "graph" => { "steps" => [ { "key" => "a", "name" => "A", "kind" => "agent", "instructions" => "{{port:x}}" } ] })

    summary = Modules::Composite.port_summary(manifest)

    assert_equal({}, summary[:ports][:out])
    assert_equal [ "a" ], summary[:ports][:in]["x"][:consumers]
  end

  test "an in port says whether it is the whole value of an action argument, nested ones included" do
    manifest = Modules::Manifest.new(
      "ports" => { "in" => { "top" => { "type" => "aixle/string@1" }, "nested" => { "type" => "aixle/string@1" },
                             "mixed" => { "type" => "aixle/string@1" }, "text" => { "type" => "aixle/string@1" } } },
      "graph" => { "steps" => [ { "key" => "a", "name" => "A", "kind" => "action",
                                  "kind_config" => { "arguments" => { "body" => "{{port:top}}", "filters" => { "ids" => [ "{{port:nested}}" ] },
                                                                      "note" => "see {{port:mixed}}" } } },
                                { "key" => "b", "name" => "B", "kind" => "agent", "instructions" => "{{port:text}}" } ] }
    )

    ports = Modules::Composite.port_summary(manifest)[:ports][:in]

    assert_equal({ "top" => true, "nested" => true, "mixed" => false, "text" => false }, ports.transform_values { |port| port[:whole_argument] })
    assert_equal [], ports["nested"][:targets], "targets keep naming only top-level arguments, the ones a binding writes to"
  end

  test "an image out port is a file whatever type the author wrote" do
    manifest = Modules::Manifest.new(
      "ports" => { "out" => { "pic" => { "type" => "aixle/string@1", "step" => "a", "output" => "image.png" },
                              "note" => { "type" => "aixle/string@1", "step" => "a", "output" => "note.json" },
                              "agent_pic" => { "type" => "aixle/string@1", "step" => "b", "output" => "chart.PNG" } } },
      "graph" => { "steps" => [ { "key" => "a", "name" => "A", "kind" => "action", "kind_config" => {} },
                                { "key" => "b", "name" => "B", "kind" => "agent", "instructions" => "draw" } ] }
    )

    out = Modules::Composite.port_summary(manifest)[:ports][:out]

    assert_equal({ "pic" => "aixle/file@1", "note" => "aixle/string@1", "agent_pic" => "aixle/file@1" }, out.transform_values { |port| port[:type] })
  end
end
