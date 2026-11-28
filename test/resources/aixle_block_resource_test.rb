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
end
