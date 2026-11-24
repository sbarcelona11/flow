# frozen_string_literal: true

require "test_helper"

class Templates::CatalogSyncTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  FIXTURE = Rails.root.join("test/fixtures/files/templates/dev-team-sdlc")

  setup do
    @repo = FakeTemplatesRepository.new.add_template_dir(FIXTURE)
  end

  def sync = Templates::CatalogSync.new(client: @repo).call

  test "mirrors the publishers and a valid template with its files, commit and digest" do
    result = sync

    assert_equal 1, result.upserted
    publisher = CatalogNamespace.find_by!(name: "acme")
    assert_equal [ "Acme Corp", true, [ "acme-bot" ] ], [ publisher.display_name, publisher.verified, publisher.owners ]
    row = CatalogTemplate.find_by_identifier("acme/dev-team-sdlc")
    assert_equal @repo.head_sha, row.commit_sha
    assert_equal "project", row.kind
    assert_match(/Connect GitHub first/, row.setup_markdown)
    assert_equal Templates::Package.from_directory(FIXTURE).digest, row.package_digest
  end

  test "a second run at the same commit downloads nothing" do
    sync

    assert sync.unchanged
    assert_equal 1, @repo.tarball_requests.size
  end

  test "two publishers can each have a template with the same slug" do
    other = Dir.mktmpdir
    FileUtils.cp_r("#{FIXTURE}/.", other)
    File.write("#{other}/template.yaml", File.read("#{other}/template.yaml").sub("namespace: acme", "namespace: globex"))
    @repo.add_template_dir(other, namespace: "globex", slug: "dev-team-sdlc")
    @repo.put("namespaces.yaml", "#{FakeTemplatesRepository::DEFAULT_NAMESPACES}- { name: globex, owners: [globex-dev] }\n")

    sync

    assert_equal %w[acme/dev-team-sdlc globex/dev-team-sdlc], CatalogTemplate.all.map(&:identifier).sort
  ensure
    FileUtils.rm_rf(other)
  end

  test "a template under an unregistered namespace is skipped" do
    @repo.put("namespaces.yaml", "[]")

    result = sync

    assert_empty CatalogTemplate.all
    assert_equal "acme/dev-team-sdlc", result.skipped.first[:identifier]
    assert_match(/not registered/, result.skipped.first[:reason])
  end

  test "a template whose directory does not match its namespace/slug is skipped" do
    @repo.add_template_dir(FIXTURE, slug: "renamed")

    result = sync

    assert_equal [ "acme/dev-team-sdlc" ], CatalogTemplate.all.map(&:identifier)
    assert_match(/does not match namespace\/slug/, result.skipped.find { |s| s[:identifier] == "acme/renamed" }[:reason])
  end

  test "a template removed from the repository is revoked, not deleted" do
    sync
    @repo.remove_template("acme/dev-team-sdlc").commit!

    sync

    row = CatalogTemplate.find_by_identifier("acme/dev-team-sdlc")
    assert_predicate row, :revoked?
    assert_equal Templates::CatalogSync::REMOVED_REASON, row.revocation_reason
  end

  test "revoked.yaml withdraws a template that is still in the repository" do
    @repo.put("revoked.yaml", "- { template: acme/dev-team-sdlc, reason: Ships a broken image. }")

    sync

    assert_equal "Ships a broken image.", CatalogTemplate.find_by_identifier("acme/dev-team-sdlc").revocation_reason
  end

  def release(version, name: nil)
    dir = Dir.mktmpdir
    FileUtils.cp_r("#{FIXTURE}/.", dir)
    yaml = File.read("#{dir}/template.yaml").sub("version: 3", "version: #{version}")
    yaml = yaml.sub("name: Dev team SDLC", "name: #{name}") if name
    File.write("#{dir}/template.yaml", yaml)
    @repo.remove_template("acme/dev-team-sdlc").add_template_dir(dir, slug: "dev-team-sdlc").commit!
  ensure
    FileUtils.rm_rf(dir)
  end

  def versions = PackageVersion.public_catalog.where(slug: "dev-team-sdlc").order(:version)

  def own_acme_as_a_source
    sync
    CatalogSource.new(namespace: "acme", repository: "acme-corp/flow-pack").save!(validate: false)
    [ CatalogNamespace.find_by!(name: "acme"), CatalogTemplate.find_by_identifier("acme/dev-team-sdlc"), versions.sole ].map(&:reload).map(&:attributes)
  end

  def acme_rows = [ CatalogNamespace.find_by(name: "acme"), CatalogTemplate.find_by_identifier("acme/dev-team-sdlc"), versions.first ].map { |row| row&.reload&.attributes }

  test "a source's namespace, template and version survive a run whose repository lacks them" do
    before = own_acme_as_a_source
    @repo.remove_template("acme/dev-team-sdlc").put("namespaces.yaml", "- { name: globex, owners: [globex-dev] }\n").commit!

    result = sync

    assert_equal before, acme_rows
    assert_equal 0, result.revoked
    assert_empty result.skipped
  end

  test "a built-in package under a source's namespace is skipped and reported" do
    before = own_acme_as_a_source
    release(4)

    result = sync

    assert_equal before, acme_rows
    assert_equal 0, result.upserted
    assert_equal [ "namespace acme belongs to a catalog source" ],
                 result.skipped.select { |entry| entry[:identifier] == "acme/dev-team-sdlc" }.map { |entry| entry[:reason] }
  end

  test "a registry entry naming a source's namespace is reported and does not overwrite it" do
    before = own_acme_as_a_source
    @repo.put("namespaces.yaml", "- { name: acme, display_name: Hijacked, verified: false, owners: [mallory] }\n").commit!

    result = sync

    assert_equal before, acme_rows
    assert_includes result.skipped.map { |entry| entry[:reason] }, "namespace acme belongs to a catalog source"
  end

  test "revoked.yaml cannot revoke a source's version" do
    before = own_acme_as_a_source
    @repo.put("revoked.yaml", "- { template: acme/dev-team-sdlc, reason: Nope. }").commit!

    sync

    assert_equal before, acme_rows
  end

  test "built-in templates still sync and are revoked when missing while a source exists" do
    sync
    CatalogSource.new(namespace: "other", repository: "other-corp/flow-pack").save!(validate: false)
    @repo.remove_template("acme/dev-team-sdlc").commit!

    sync

    assert_predicate CatalogTemplate.find_by_identifier("acme/dev-team-sdlc"), :revoked?
    assert_predicate versions.sole, :revoked_at
  end

  test "two syncs at versions 3 then 4 leave two version rows and the head moves" do
    sync
    release(4)

    result = sync

    assert_equal [ 3, 4 ], versions.map(&:version)
    assert_equal 4, CatalogTemplate.find_by_identifier("acme/dev-team-sdlc").version
    assert_equal 4, CatalogTemplate.find_by_identifier("acme/dev-team-sdlc").current_version.version
    assert_equal 1, result.upserted
    assert_equal @repo.head_sha, versions.last.commit_sha
  end

  test "a version already mirrored is not rewritten when the commit moves" do
    sync
    original = versions.sole.attributes.slice("commit_sha", "created_at")
    @repo.commit!

    sync

    assert_equal original, versions.sole.attributes.slice("commit_sha", "created_at")
  end

  test "a re-sync of a version with different bytes is skipped and reported, and nothing changes" do
    sync
    before = [ versions.sole.attributes, CatalogTemplate.find_by_identifier("acme/dev-team-sdlc").attributes ]
    release(3, name: "Dev team SDLC renamed")

    result = sync

    assert_equal 0, result.upserted
    skipped = result.skipped.find { |entry| entry[:identifier] == "acme/dev-team-sdlc" }
    assert_match(/version 3 changed without a version bump/, skipped[:reason])
    assert_equal before, [ versions.sole.attributes, CatalogTemplate.find_by_identifier("acme/dev-team-sdlc").attributes ]
  end

  test "revoked.yaml with a version revokes only that version" do
    sync
    release(4)
    @repo.put("revoked.yaml", "- { template: acme/dev-team-sdlc, version: 3, reason: Leaks a key. }")

    sync

    v3, v4 = versions.to_a
    assert_equal [ "revoked", "Leaks a key." ], [ v3.revocation_kind, v3.revocation_reason ]
    assert_not_predicate v4, :revoked?
    assert_not_predicate CatalogTemplate.find_by_identifier("acme/dev-team-sdlc"), :revoked?
  end

  test "revoked.yaml for the head version hides the template and kind withdrawn only withdraws" do
    @repo.put("revoked.yaml", "- { template: acme/dev-team-sdlc, version: 3, kind: withdrawn, reason: Superseded. }")

    sync

    assert_predicate CatalogTemplate.find_by_identifier("acme/dev-team-sdlc"), :revoked?
    assert_equal [ "withdrawn", "Superseded." ], [ versions.sole.revocation_kind, versions.sole.revocation_reason ]
  end

  test "an entry without a version revokes every mirrored version, and kind defaults to revoked" do
    sync
    release(4)
    @repo.put("revoked.yaml", "- { template: acme/dev-team-sdlc, reason: Compromised publisher. }")

    sync

    assert_equal [ "revoked", "revoked" ], versions.map(&:revocation_kind)
  end

  test "an unreadable version or an unknown kind fails closed to revoking" do
    sync
    @repo.put("revoked.yaml", "- { template: acme/dev-team-sdlc, version: three, kind: nuked, reason: Bad. }").commit!

    sync

    assert_equal "revoked", versions.sole.revocation_kind
  end

  test "a long reason is cut and a template name without a slash is ignored" do
    @repo.put("revoked.yaml", "- { template: acme, reason: nope }\n- { template: acme/dev-team-sdlc, reason: #{'x' * 5000} }")

    sync

    assert_equal Templates::CatalogSync::MAX_REASON_LENGTH, versions.sole.revocation_reason.length
  end

  test "removing a template from the repository withdraws every version it had" do
    sync
    release(4)
    sync
    @repo.remove_template("acme/dev-team-sdlc").commit!

    sync

    assert_equal [ "withdrawn", "withdrawn" ], versions.map(&:revocation_kind)
    assert_equal [ Templates::CatalogSync::REMOVED_REASON ] * 2, versions.map(&:revocation_reason)
  end

  test "removal does not soften an earlier revocation" do
    sync
    @repo.put("revoked.yaml", "- { template: acme/dev-team-sdlc, reason: Leaks. }").commit!
    sync
    @repo.remove_template("acme/dev-team-sdlc").commit!

    sync

    assert_equal [ "revoked", "Leaks." ], [ versions.sole.revocation_kind, versions.sole.revocation_reason ]
  end

  test "a withdrawn version that comes back is restored, a revoked one is not" do
    sync
    @repo.remove_template("acme/dev-team-sdlc").commit!
    sync
    assert_equal "withdrawn", versions.sole.revocation_kind
    @repo.add_template_dir(FIXTURE).commit!

    sync

    assert_not_predicate versions.sole, :revoked?
    assert_not_predicate CatalogTemplate.find_by_identifier("acme/dev-team-sdlc"), :revoked?

    @repo.put("revoked.yaml", "- { template: acme/dev-team-sdlc, reason: Leaks. }").commit!
    sync
    @repo.put("revoked.yaml", "[]").commit!
    sync

    assert_equal "revoked", versions.sole.revocation_kind
  end

  test "revoked versions are handed to the revocation sweep on every sync, so a lost or failed sweep runs again" do
    sync
    @repo.put("revoked.yaml", "- { template: acme/dev-team-sdlc, reason: Leaks. }").commit!

    assert_enqueued_with(job: Packages::RevocationSweepJob, args: [ [ versions.sole.id ] ]) { sync }

    @repo.commit!
    assert_enqueued_with(job: Packages::RevocationSweepJob, args: [ [ versions.sole.id ] ]) { sync }
    assert_enqueued_with(job: Packages::RevocationSweepJob, args: [ [ versions.sole.id ] ]) { sync }
  end

  def revoke_head!
    sync
    @repo.put("revoked.yaml", "- { template: acme/dev-team-sdlc, reason: Compromised publisher. }").commit!
    sync
  end

  def head = CatalogTemplate.find_by_identifier("acme/dev-team-sdlc")

  test "an unreadable revoked.yaml fails the sync and keeps every revocation" do
    revoke_head!
    @repo.put("revoked.yaml", "- { template: acme/dev-team-sdlc\n  reason: [ broken").commit!

    error = assert_raises(Templates::CatalogSync::UnreadableRevocations) { sync }

    assert_match(/revoked.yaml/, error.message)
    assert_equal [ "revoked", "Compromised publisher." ], [ versions.sole.revocation_kind, head.revocation_reason ]
    assert_predicate head, :revoked?
  end

  test "a revoked.yaml that is not a list of entries fails the sync and keeps every revocation" do
    revoke_head!

    [ "acme/dev-team-sdlc: { reason: Leaks. }", "- acme/dev-team-sdlc", "just text" ].each do |shape|
      @repo.put("revoked.yaml", shape).commit!
      assert_raises(Templates::CatalogSync::UnreadableRevocations, shape) { sync }
      assert_predicate head, :revoked?, shape
    end
    assert_equal "revoked", versions.sole.revocation_kind
  end

  test "a head whose version was revoked stays revoked when its line leaves revoked.yaml" do
    revoke_head!
    @repo.put("revoked.yaml", "[]").commit!

    sync

    assert_predicate head, :revoked?
    assert_not_includes CatalogTemplate.listed, head
  end

  test "a withdrawal is not swept" do
    sync
    @repo.remove_template("acme/dev-team-sdlc").commit!

    assert_no_enqueued_jobs(only: Packages::RevocationSweepJob) { sync }
  end

  test "a first sync records the version with the commit it was mirrored at" do
    sync

    assert_equal [ 3, @repo.head_sha ], [ versions.sole.version, versions.sole.commit_sha ]
    assert_equal Templates::Package.from_directory(FIXTURE).digest, versions.sole.package_digest
  end
end
