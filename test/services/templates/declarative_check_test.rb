# frozen_string_literal: true

require "test_helper"

class Templates::DeclarativeCheckTest < ActiveSupport::TestCase
  def package(connector:, files: {})
    base = api_package("chk")
    Templates::Package.new(definition: base.definition.merge("mcp_servers" => [ { "key" => "srv", "connector" => connector } ]), files: files)
  end

  test "a connector whose manifest file is missing or not JSON is refused" do
    missing = package(connector: { "target" => "x", "manifest" => { "path" => "nope.json" } })
    broken = package(connector: { "target" => "x", "manifest" => { "path" => "m.json" } }, files: { "m.json" => "not json" })

    [ missing, broken ].each do |pkg|
      assert_match(/cannot be resolved/, Templates::DeclarativeCheck.errors(pkg).sole)
    end
  end

  test "a connector target that is not stdio but is a package kind is refused" do
    manifest = JSON.generate("targets" => [ { "id" => "p", "kind" => "package", "transport" => "http" } ])
    pkg = package(connector: { "target" => "p", "manifest" => { "path" => "m.json" } }, files: { "m.json" => manifest })

    assert_match(/package target/, Templates::DeclarativeCheck.errors(pkg).sole)
  end

  test "a connector whose manifest is a string or whose manifest file is not a hash is refused, not raised" do
    stringy = package(connector: { "target" => "x", "manifest" => "m.json" }, files: { "m.json" => "{}" })
    listed = package(connector: { "target" => "x", "manifest" => { "path" => "m.json" } }, files: { "m.json" => "[1]" })

    [ stringy, listed ].each do |pkg|
      assert_match(/cannot be resolved/, Templates::DeclarativeCheck.errors(pkg).sole)
    end
  end
end
