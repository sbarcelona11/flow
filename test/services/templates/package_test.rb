# frozen_string_literal: true

require "test_helper"

class Templates::PackageTest < ActiveSupport::TestCase
  TEMPLATES = Rails.root.join("test/fixtures/files/templates")

  def load_fixture(name) = Templates::Package.from_directory(TEMPLATES.join(name))

  test "a package with connectors is an api package, and a workflow that uses it is a workflow package" do
    assert_equal "api", load_fixture("acme-api").kind
    assert_equal "workflow", load_fixture("acme-report").kind
  end

  test "modules alone make a module package, and an agent or skill outranks connectors" do
    base = { "format_version" => 1, "namespace" => "acme", "slug" => "x", "version" => 1, "name" => "X" }
    modules = [ { "kind" => "type", "ref" => "acme/t@1", "path" => "modules/type/t@1.json", "sha256" => "a" * 64 } ]
    connectors = [ { "key" => "a" } ]

    assert_equal "module", Templates::Package.new(definition: base.merge("modules" => modules)).kind
    assert_equal "api", Templates::Package.new(definition: base.merge("modules" => modules, "api_connectors" => connectors)).kind
    assert_equal "skill", Templates::Package.new(definition: base.merge("api_connectors" => connectors, "skills" => [ { "key" => "s" } ])).kind
  end

  test "connectors and modules count as resources, so a package with only requires is empty" do
    base = { "format_version" => 1, "namespace" => "acme", "slug" => "x", "version" => 1, "name" => "X" }

    assert_predicate Templates::Package.new(definition: base.merge("requires" => { "packages" => [] })), :empty?
    assert_not_predicate Templates::Package.new(definition: base.merge("api_connectors" => [ { "key" => "a" } ])), :empty?
    assert_not_predicate Templates::Package.new(definition: base.merge("modules" => [ { "kind" => "type" } ])), :empty?
  end

  test "dependencies are the exact pins of requires.packages" do
    api = load_fixture("acme-api")
    dependencies = load_fixture("acme-report").dependencies

    assert_equal [ { ref: "acme/acme-api@1", digest: api.digest, source: nil } ], dependencies
    assert_empty api.dependencies
  end

  test "module_manifest parses the file an entry names and refuses a missing one" do
    api = load_fixture("acme-api")
    block = api.modules.find { |entry| entry["kind"] == "block" }

    assert_equal "acme/list-clients@1", api.module_manifest(block).key
    assert_raises(Modules::Manifest::Invalid) { api.module_manifest(block.merge("path" => "modules/block/missing@1.json")) }
  end

  test "the schema follows format_version" do
    definition = { "format_version" => 2, "namespace" => "acme", "slug" => "x", "version" => 1, "name" => "X",
                   "workflows" => [ { "key" => "w", "name" => "W", "run_inputs" => [], "steps" => [ { "key" => "a", "name" => "A" } ] } ] }

    assert_empty Templates::Package.schema_for(2).validate(definition).to_a
    assert_includes Templates::Package.schema_for(1).validate(definition).map { |error| error["data_pointer"] }, "/format_version"
    assert_same Templates::Package.schema_for(2), Templates::Package.schema_for(2)
  end

  test "both formats are installable" do
    assert Templates::Package.installable_format?(1)
    assert Templates::Package.installable_format?(2)
    assert_not Templates::Package.installable_format?(3)
  end

  test "format_version is the integer the definition declares" do
    assert_equal 2, Templates::Package.new(definition: { "format_version" => 2 }).format_version
    assert_nil Templates::Package.new(definition: { "format_version" => "2" }).format_version
  end
end
