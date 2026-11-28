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
end
