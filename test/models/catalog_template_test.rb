# frozen_string_literal: true

require "test_helper"

class CatalogTemplateTest < ActiveSupport::TestCase
  FIXTURE = Rails.root.join("test/fixtures/files/templates/dev-team-sdlc")

  test "a template is installable in format 1 and 2, not in an unknown format" do
    definition = Templates::Package.from_directory(FIXTURE).definition

    installable = [ 1, 2, 3 ].map do |format|
      CatalogTemplate.new.assign_package(Templates::Package.new(definition: definition.merge("format_version" => format)), commit_sha: "a" * 40).installable
    end

    assert_equal [ true, true, false ], installable
  end

  test "current_version is the mirrored version the head row stands for" do
    package = Templates::Package.from_directory(FIXTURE)
    row = CatalogTemplate.new.assign_package(package, commit_sha: "a" * 40).tap(&:save!)
    assert_nil row.current_version

    PackageVersion.record_public!(package, "a" * 40)

    assert_equal [ "acme", "dev-team-sdlc", 3 ], row.current_version.then { |v| [ v.namespace, v.slug, v.version ] }
    assert_nil row.current_version.company_id
  end

  test "current_version never returns a held or rejected row" do
    package = Templates::Package.from_directory(FIXTURE)
    row = CatalogTemplate.new.assign_package(package, commit_sha: "a" * 40).tap(&:save!)
    PackageVersion.record_public!(package, "a" * 40, review_state: "held")

    assert_nil row.current_version

    PackageVersion.public_catalog.sole.approve!(by: nil)

    assert_equal 3, row.current_version.version
  end
end
