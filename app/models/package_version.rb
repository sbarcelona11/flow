# frozen_string_literal: true

# One published version of a package, public (mirrored by Templates::CatalogSync) or private to a company. Append-only:
# a version's bytes never change, so a dependency pinned to `ref + digest` means the same thing for as long as it exists.
# Only the revocation columns move. `catalog_templates` stays the public head listing.
class PackageVersion < ApplicationRecord
  REVOCATION_KINDS = %w[withdrawn revoked].freeze
  REVIEW_STATES = %w[held approved rejected].freeze
  MUTABLE_COLUMNS = %w[revoked_at revocation_kind revocation_reason revoked_by_id updated_at install_count
                       review_state reviewed_by_id reviewed_at review_note].freeze

  belongs_to :company, optional: true
  belongs_to :published_by, class_name: "User", optional: true
  belongs_to :source_project, class_name: "Project", optional: true
  belongs_to :revoked_by, class_name: "User", optional: true
  belongs_to :reviewed_by, class_name: "User", optional: true

  validates :namespace, :slug, :name, :package_digest, presence: true
  validates :version, numericality: { only_integer: true, greater_than: 0 }
  validates :kind, inclusion: { in: Templates::Package::KINDS }
  validates :revocation_kind, inclusion: { in: REVOCATION_KINDS }, allow_nil: true
  validates :review_state, inclusion: { in: REVIEW_STATES }
  validate :source_is_public_or_private

  before_update :only_the_revocation_changes

  scope :public_catalog, -> { where(company_id: nil) }
  scope :for_company, ->(company) { where(company_id: company.id) }
  scope :visible_to, ->(company) { where(company_id: [ nil, company.id ]) }
  scope :approved, -> { where(review_state: "approved") }
  scope :held, -> { where(review_state: "held") }
  scope :awaiting_review, -> { public_catalog.held.where(revoked_at: nil) }
  scope :rejected, -> { where(review_state: "rejected") }
  scope :installable, -> { where(revoked_at: nil, review_state: "approved") }

  # The newest installable version of each package, in the given companies' private catalogs.
  def self.newest_installable(company_ids)
    newest = where(company_id: company_ids).installable.order(:company_id, :slug, version: :desc)
                                           .select("DISTINCT ON (package_versions.company_id, package_versions.slug) package_versions.id")
    where(id: newest)
  end

  # Adds a version to the public history. :inserted for a new (namespace, slug, version), :unchanged for the same bytes,
  # :changed when the version number is mirrored already with another digest, in which case nothing is written.
  def self.record_public!(package, commit_sha, review_state: "approved")
    existing = public_catalog.find_by(namespace: package.namespace, slug: package.slug, version: package.version)
    return (existing.package_digest == package.digest ? :unchanged : :changed) if existing

    create!(
      namespace: package.namespace, slug: package.slug, version: package.version, kind: package.kind, name: package.name,
      summary: package.definition["summary"], definition: package.definition, files: CatalogTemplate.serialize_files(package),
      package_digest: package.digest, commit_sha: commit_sha, review_state: review_state
    )
    :inserted
  end

  def identifier = "#{namespace}/#{slug}"

  def ref = "#{identifier}@#{version}"

  def private? = company_id.present?

  def revoked? = revoked_at.present?

  def approved? = review_state == "approved"

  def installable_now? = !revoked? && approved? && installable?

  def installable? = definition["format_version"] == Templates::Package::FORMAT_VERSION

  def to_package
    Templates::Package.new(
      definition: definition,
      files: files.transform_values { |file| Base64.strict_decode64(file.fetch("base64")) }
    )
  end

  # "company" (published by a member), "verified" (public, verified namespace) or "community" (public, maintainer-reviewed).
  def readme = to_package.readme

  def setup_markdown = to_package.setup_markdown

  def categories = []

  def trust(publisher)
    return "company" if private?

    publisher&.verified ? "verified" : "community"
  end

  # A withdrawal can harden into a revocation, never the other way round, and the first time stays the revoked time. A
  # repeat keeps the first reason and who gave it.
  def revoke!(kind:, reason:, by:)
    raise ArgumentError, "kind must be one of #{REVOCATION_KINDS.join(', ')}" unless REVOCATION_KINDS.include?(kind)
    raise ArgumentError, "a reason is required" if reason.to_s.strip.empty?
    return self if revocation_kind == "revoked" || revocation_kind == kind

    update!(revoked_at: revoked_at || Time.current, revocation_kind: kind, revocation_reason: reason, revoked_by: by)
    self
  end

  def approve!(by:)
    review!("approved", by: by, note: nil)
  end

  def reject!(by:, note:)
    raise ArgumentError, "a note is required" if note.to_s.strip.empty?

    review!("rejected", by: by, note: note)
  end

  # Lifts a withdrawal (the package is back in the repository). A revocation is never lifted.
  def restore!
    return self unless revocation_kind == "withdrawn"

    update!(revoked_at: nil, revocation_kind: nil, revocation_reason: nil, revoked_by: nil)
    self
  end

  private

  def review!(state, by:, note:)
    raise ArgumentError, "only a held version can be reviewed" unless review_state == "held"

    update!(review_state: state, reviewed_by: by, reviewed_at: Time.current, review_note: note)
    self
  end

  def source_is_public_or_private
    return errors.add(:commit_sha, "is required for a public version") if company_id.nil? && commit_sha.blank?

    errors.add(:commit_sha, "belongs to a public version only") if company_id.present? && commit_sha.present?
  end

  def only_the_revocation_changes
    frozen_changes = changed - MUTABLE_COLUMNS
    raise ActiveRecord::ReadOnlyRecord, "a published version only changes its revocation and review (#{frozen_changes.join(', ')})" if frozen_changes.any?
  end
end
