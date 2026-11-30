# frozen_string_literal: true

require "test_helper"

class PackageVersionTest < ActiveSupport::TestCase
  FIXTURE = Rails.root.join("test/fixtures/files/templates/dev-team-sdlc")

  def package = Templates::Package.from_directory(FIXTURE)

  test "a public version needs a commit and a private one a company, and the DB agrees" do
    assert_predicate build(:package_version), :valid?
    assert_predicate build(:package_version, :company), :valid?
    assert_not build(:package_version, commit_sha: nil).valid?
    assert_not build(:package_version, :company, commit_sha: "abc").valid?

    assert_db_refuses do
      PackageVersion.new(attributes_for(:package_version, commit_sha: nil)).save!(validate: false)
    end
    assert_db_refuses do
      PackageVersion.new(attributes_for(:package_version, company_id: create(:company).id)).save!(validate: false)
    end
  end

  test "the DB refuses a revocation kind without a time, and a time without a kind" do
    assert_db_refuses do
      PackageVersion.new(attributes_for(:package_version, revocation_kind: "revoked")).save!(validate: false)
    end
    assert_db_refuses do
      PackageVersion.new(attributes_for(:package_version, revoked_at: Time.current)).save!(validate: false)
    end
    assert_db_refuses do
      PackageVersion.new(attributes_for(:package_version, revoked_at: Time.current, revocation_kind: "gone")).save!(validate: false)
    end
  end

  test "a version number is unique per catalog, and a company may reuse one the public catalog has" do
    first = create(:package_version, namespace: "acme", slug: "x", version: 1)

    assert_raises(ActiveRecord::RecordNotUnique) do
      PackageVersion.new(attributes_for(:package_version, namespace: "acme", slug: "x", version: 1)).save!(validate: false)
    end
    assert_predicate create(:package_version, :company, namespace: "acme", slug: "x", version: 1), :persisted?
    assert_predicate first, :persisted?
  end

  test "scopes split the public catalog from a company's and hide revoked versions" do
    company = create(:company)
    other = create(:company)
    public_version = create(:package_version)
    mine = create(:package_version, :company, company: company)
    theirs = create(:package_version, :company, company: other)
    gone = create(:package_version)
    gone.revoke!(kind: "withdrawn", reason: "removed", by: nil)

    assert_equal [ public_version, gone ].sort_by(&:id), PackageVersion.public_catalog.sort_by(&:id)
    assert_equal [ mine ], PackageVersion.for_company(company).to_a
    assert_equal [ public_version, gone, mine ].sort_by(&:id), PackageVersion.visible_to(company).sort_by(&:id)
    assert_not_includes PackageVersion.visible_to(company), theirs
    assert_equal [ public_version, mine ].sort_by(&:id), PackageVersion.visible_to(company).installable.sort_by(&:id)
  end

  test "to_package gives back the mirrored package byte for byte" do
    template = CatalogTemplate.new.assign_package(package, commit_sha: "a" * 40)
    version = PackageVersion.record_public!(package, "a" * 40)

    assert_equal :inserted, version
    row = PackageVersion.find_by!(namespace: "acme", slug: "dev-team-sdlc", version: 3)
    assert_equal package.digest, row.to_package.digest
    assert_equal template.files, row.files
  end

  test "record_public! inserts a new version, ignores an equal digest and reports a changed one" do
    assert_equal :inserted, PackageVersion.record_public!(package, "a" * 40)
    assert_equal :unchanged, PackageVersion.record_public!(package, "b" * 40)
    assert_equal "a" * 40, PackageVersion.sole.commit_sha

    changed = Templates::Package.new(definition: package.definition.merge("name" => "Renamed"), files: package.files)
    assert_equal :changed, PackageVersion.record_public!(changed, "c" * 40)
    assert_equal "Dev team SDLC", PackageVersion.sole.name
  end

  test "everything but the revocation is immutable after create" do
    version = create(:package_version)

    assert_raises(ActiveRecord::ReadOnlyRecord) { version.update!(name: "Other") }
    assert_raises(ActiveRecord::ReadOnlyRecord) { version.update!(package_digest: "0" * 64) }
    assert_raises(ActiveRecord::ReadOnlyRecord) { version.update!(definition: { "a" => 1 }) }
    assert_equal "Package", version.reload.name

    version.revoke!(kind: "revoked", reason: "Leaks a key.", by: nil)
    assert_predicate version.reload, :revoked?
    assert_equal "revoked", version.revocation_kind
    assert_equal "Leaks a key.", version.revocation_reason
  end

  test "revoke! refuses an unknown kind and a blank reason" do
    version = create(:package_version)

    assert_raises(ArgumentError) { version.revoke!(kind: "gone", reason: "x", by: nil) }
    assert_raises(ArgumentError) { version.revoke!(kind: "revoked", reason: " ", by: nil) }
    assert_not_predicate version.reload, :revoked?
  end

  test "a withdrawal can become a revocation, and a revocation is never softened" do
    version = create(:package_version)
    version.revoke!(kind: "withdrawn", reason: "removed", by: nil)
    first_time = version.revoked_at

    version.revoke!(kind: "revoked", reason: "leaks", by: nil)
    assert_equal "revoked", version.reload.revocation_kind
    assert_equal first_time.to_i, version.revoked_at.to_i

    version.revoke!(kind: "withdrawn", reason: "removed again", by: nil)
    assert_equal [ "revoked", "leaks" ], [ version.reload.revocation_kind, version.revocation_reason ]
  end

  test "a second withdrawal keeps the first reason and who withdrew it" do
    version = create(:package_version)
    first = create(:user)
    version.revoke!(kind: "withdrawn", reason: "superseded", by: first)

    again = PackageVersion.find(version.id).revoke!(kind: "withdrawn", reason: "again", by: create(:user))

    assert_not again.saved_changes?, "a repeat writes nothing, so it is not audited twice"
    assert_equal [ "superseded", first.id ], [ version.reload.revocation_reason, version.revoked_by_id ]
  end

  test "trust is company for a private version, verified for a verified namespace and community otherwise" do
    verified = CatalogNamespace.new(name: "acme", verified: true)
    unverified = CatalogNamespace.new(name: "acme", verified: false)

    assert_equal "company", build(:package_version, :company).trust(nil)
    assert_equal "verified", build(:package_version).trust(verified)
    assert_equal "community", build(:package_version).trust(unverified)
    assert_equal "community", build(:package_version).trust(nil)
  end

  test "a new public version is approved and installable" do
    version = create(:package_version)

    assert_equal "approved", version.review_state
    assert_includes PackageVersion.installable, version
    assert_includes PackageVersion.approved, version
  end

  test "held and rejected versions are never installable" do
    held = create(:package_version, review_state: "held")
    rejected = create(:package_version, review_state: "rejected")

    assert_empty PackageVersion.installable.where(id: [ held.id, rejected.id ])
    assert_equal [ held ], PackageVersion.held.to_a
    assert_equal [ rejected ], PackageVersion.rejected.to_a
  end

  test "the database refuses an unknown review state" do
    assert_db_refuses { PackageVersion.new(attributes_for(:package_version, review_state: "maybe")).save!(validate: false) }
  end

  test "approve! records who approved a held version and when" do
    reviewer = create(:user)
    version = create(:package_version, review_state: "held")

    version.approve!(by: reviewer)

    assert_equal "approved", version.reload.review_state
    assert_equal reviewer, version.decided_by
    assert_not_nil version.decided_at
  end

  test "reject! needs a note and records the reviewer" do
    reviewer = create(:user)
    version = create(:package_version, review_state: "held")

    assert_raises(ArgumentError) { version.reject!(by: reviewer, note: " ") }
    version.reject!(by: reviewer, note: "not ours")

    assert_equal [ "rejected", "not ours", reviewer ], [ version.reload.review_state, version.review_note, version.decided_by ]
  end

  test "a review only moves a held version" do
    approved = create(:package_version)
    rejected = create(:package_version, review_state: "rejected")

    assert_raises(ArgumentError) { approved.approve!(by: create(:user)) }
    assert_raises(ArgumentError) { approved.reject!(by: create(:user), note: "late") }
    assert_raises(ArgumentError) { rejected.approve!(by: create(:user)) }
  end

  test "the review does not unlock the definition" do
    version = create(:package_version, review_state: "held")
    version.approve!(by: create(:user))

    assert_raises(ActiveRecord::ReadOnlyRecord) { version.update!(definition: { "x" => 1 }) }
  end

  test "a held or rejected version is not installable now" do
    definition = { "format_version" => Templates::Package::FORMAT_VERSION }

    assert_predicate build(:package_version, definition: definition), :installable_now?
    assert_not build(:package_version, definition: definition, review_state: "held").installable_now?
    assert_not build(:package_version, definition: definition, review_state: "rejected").installable_now?
  end

  test "a version is installable in format 1 and 2, not in an unknown format" do
    installable = [ 1, 2, 3 ].map { |format| build(:package_version, definition: { "format_version" => format }).installable? }

    assert_equal [ true, true, false ], installable
  end

  test "record_public! can insert a version held for review" do
    assert_equal :inserted, PackageVersion.record_public!(package, "abc123", review_state: "held")

    assert_equal "held", PackageVersion.sole.review_state
  end
end
