# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261122152000_add_package_provenance")

class AddPackageProvenanceTest < ActiveSupport::TestCase
  FIXTURE = Rails.root.join("test/fixtures/files/templates/dev-team-sdlc")

  setup do
    @project = create(:project, :standalone)
    @package = Templates::Package.from_directory(FIXTURE)
    @template = CatalogTemplate.new.assign_package(@package, commit_sha: "a" * 40).tap(&:save!)
  end

  def backfill
    migration = AddPackageProvenance.new
    migration.suppress_messages { migration.backfill }
  end

  def install(**attrs)
    TemplateInstall.create!({ project: @project, namespace: "acme", slug: "dev-team-sdlc", version: 3, commit_sha: "a" * 40,
                              package_digest: @package.digest, idempotency_key: SecureRandom.hex(4) }.merge(attrs))
  end

  test "every mirrored template becomes one public version, and running it twice adds nothing" do
    assert_difference -> { PackageVersion.count }, 1 do
      backfill
      backfill
    end

    version = PackageVersion.sole
    assert_nil version.company_id
    assert_equal [ @template.package_digest, @template.commit_sha, @template.files ],
                 [ version.package_digest, version.commit_sha, version.files ]
    assert_equal @package.digest, version.to_package.digest
    assert_not_predicate version, :revoked?
  end

  test "a mirrored row that was removed becomes withdrawn, and one the maintainers revoked stays revoked" do
    @template.update!(revoked_at: Time.current, revocation_reason: Templates::CatalogSync::REMOVED_REASON)
    backfill
    assert_equal "withdrawn", PackageVersion.sole.revocation_kind

    PackageVersion.delete_all
    @template.update!(revocation_reason: "Ships a broken image.")
    backfill
    version = PackageVersion.sole
    assert_equal [ "revoked", "Ships a broken image." ], [ version.revocation_kind, version.revocation_reason ]
  end

  test "an install links to the version with the same ref and digest, and to nothing else" do
    matching = install
    other_digest = install(package_digest: "f" * 64)
    other_version = install(version: 2)

    backfill

    assert_equal PackageVersion.sole.id, matching.reload.package_version_id
    assert_nil other_digest.reload.package_version_id
    assert_nil other_version.reload.package_version_id
  end
end
