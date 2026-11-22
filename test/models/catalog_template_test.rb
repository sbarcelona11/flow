# frozen_string_literal: true

require "test_helper"

class CatalogTemplateTest < ActiveSupport::TestCase
  FIXTURE = Rails.root.join("test/fixtures/files/templates/dev-team-sdlc")

  test "current_version is the mirrored version the head row stands for" do
    package = Templates::Package.from_directory(FIXTURE)
    row = CatalogTemplate.new.assign_package(package, commit_sha: "a" * 40).tap(&:save!)
    assert_nil row.current_version

    PackageVersion.record_public!(package, "a" * 40)

    assert_equal [ "acme", "dev-team-sdlc", 3 ], row.current_version.then { |v| [ v.namespace, v.slug, v.version ] }
    assert_nil row.current_version.company_id
  end
end
