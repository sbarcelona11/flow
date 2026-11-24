# frozen_string_literal: true

require "test_helper"

class Templates::VersionReviewTest < ActiveSupport::TestCase
  setup do
    @source = CatalogSource.create!(namespace: "partner", repository: "partner-corp/flow-pack")
    @admin = create(:user)
  end

  def held(version, slug: "billing", sha: "a" * 40)
    package = api_package(slug, namespace: "partner", version: version)
    PackageVersion.record_public!(package, sha, review_state: "held")
    PackageVersion.public_catalog.find_by!(namespace: "partner", slug: slug, version: version)
  end

  def head(slug = "billing") = CatalogTemplate.find_by(namespace: "partner", slug: slug)

  test "approving a first version creates the head and lists it" do
    version = held(1)
    assert_nil head

    Templates::VersionReview.approve!(version, by: @admin)

    assert_equal [ "approved", @admin ], [ version.reload.review_state, version.reviewed_by ]
    assert_equal [ 1, "a" * 40, version.package_digest ], [ head.version, head.commit_sha, head.package_digest ]
    assert_not_nil head.synced_at
    assert_includes CatalogTemplate.listed, head
    assert_equal version, head.current_version
  end

  test "approving a newer version moves the head and keeps the install count" do
    first = held(1)
    Templates::VersionReview.approve!(first, by: @admin)
    head.update!(install_count: 7)
    second = held(2, sha: "b" * 40)

    Templates::VersionReview.approve!(second, by: @admin)

    assert_equal [ 2, "b" * 40, 7 ], [ head.version, head.commit_sha, head.install_count ]
  end

  test "approving an older version after a newer approved one leaves the head alone" do
    first = held(1)
    second = held(2, sha: "b" * 40)
    Templates::VersionReview.approve!(second, by: @admin)

    Templates::VersionReview.approve!(first, by: @admin)

    assert_equal 2, head.version
    assert_equal "approved", first.reload.review_state
  end

  test "a held newer version leaves the head until approved" do
    Templates::VersionReview.approve!(held(1), by: @admin)
    held(2, sha: "b" * 40)

    assert_equal 1, head.version
  end

  test "reject keeps the row, records the note and never lists it" do
    version = held(1)

    Templates::VersionReview.reject!(version, by: @admin, note: "unsafe")

    assert_equal [ "rejected", "unsafe" ], [ version.reload.review_state, version.review_note ]
    assert_nil head
    assert_not_includes PackageVersion.installable, version
  end

  test "a version that is not held cannot be approved or rejected" do
    version = held(1)
    Templates::VersionReview.approve!(version, by: @admin)

    assert_raises(ArgumentError) { Templates::VersionReview.approve!(version, by: @admin) }
    assert_raises(ArgumentError) { Templates::VersionReview.reject!(version, by: @admin, note: "late") }
  end

  test "a version of a suspended source cannot be approved" do
    version = held(1)
    CatalogSources::Suspension.suspend!(@source, reason: "abuse", by: @admin)

    assert_raises(ArgumentError) { Templates::VersionReview.approve!(version.reload, by: @admin) }
    assert_equal "held", version.reload.review_state
    assert_nil head
  end

  test "an approved first version is visible to the personal catalog search" do
    Templates::VersionReview.approve!(held(1), by: @admin)

    assert_equal [ "partner/billing" ], CatalogTemplate.listed.map(&:identifier)
    assert PackageVersion.installable.exists?(namespace: "partner", slug: "billing", version: 1)
  end
end
