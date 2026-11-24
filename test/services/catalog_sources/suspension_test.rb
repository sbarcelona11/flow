# frozen_string_literal: true

require "test_helper"

class CatalogSources::SuspensionTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @source = CatalogSource.create!(namespace: "partner", repository: "partner-corp/flow-pack")
    @admin = create(:user)
  end

  def version(number, state, slug: "billing")
    package = api_package(slug, namespace: "partner", version: number)
    PackageVersion.record_public!(package, "a" * 40, review_state: state)
    PackageVersion.public_catalog.find_by!(namespace: "partner", slug: slug, version: number)
  end

  def suspend! = CatalogSources::Suspension.suspend!(@source, reason: "abuse", by: @admin)

  test "suspending revokes held, rejected and approved versions and the head" do
    approved = version(1, "approved")
    held = version(2, "held")
    rejected = version(3, "rejected")
    CatalogTemplate.new.assign_package(approved.to_package, commit_sha: "a" * 40).save!
    other = version(1, "approved", slug: "other")

    assert_enqueued_with(job: Packages::RevocationSweepJob) { suspend! }

    assert_equal %w[suspended abuse], [ @source.status, @source.suspension_reason ]
    assert_not_nil @source.suspended_at
    [ approved, held, rejected, other ].each do |row|
      row.reload
      assert_equal [ "revoked", "abuse", @admin ], [ row.revocation_kind, row.revocation_reason, row.revoked_by ]
    end
    head = CatalogTemplate.find_by!(namespace: "partner", slug: "billing")
    assert_equal [ "abuse", true ], [ head.revocation_reason, head.revoked? ]
    assert_not_includes CatalogTemplate.listed, head
  end

  test "the sweep is enqueued for the revoked ids in slices after the transaction commits" do
    rows = [ version(1, "held"), version(2, "approved") ]
    stub_const_max_ids(1) { suspend! }

    jobs = enqueued_jobs.select { |job| job["job_class"] == "Packages::RevocationSweepJob" }
    assert_equal rows.map(&:id).sort, jobs.flat_map { |job| job["arguments"].first }.sort
    assert_equal [ 1, 1 ], jobs.map { |job| job["arguments"].first.size }
  end

  test "a source with no versions suspends cleanly" do
    assert_no_enqueued_jobs { suspend! }

    assert @source.reload.suspended?
  end

  test "reactivating clears the suspension and lifts no revocation" do
    row = version(1, "approved")
    suspend!

    CatalogSources::Suspension.reactivate!(@source)

    assert_equal [ "active", nil, nil ], [ @source.reload.status, @source.suspended_at, @source.suspension_reason ]
    assert_equal "revoked", row.reload.revocation_kind
  end

  test "a sync of a suspended source is refused" do
    suspend!

    assert_raises(ArgumentError) { Templates::CatalogSync.new(client: FakeTemplatesRepository.new, source: @source) }
  end

  private

  def stub_const_max_ids(value)
    original = Packages::RevocationSweepJob::MAX_IDS
    Packages::RevocationSweepJob.send(:remove_const, :MAX_IDS)
    Packages::RevocationSweepJob.const_set(:MAX_IDS, value)
    yield
  ensure
    Packages::RevocationSweepJob.send(:remove_const, :MAX_IDS)
    Packages::RevocationSweepJob.const_set(:MAX_IDS, original)
  end
end
