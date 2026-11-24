# frozen_string_literal: true

# A temporary public URL to the current bytes of one file, for a service that has to fetch it (a social network, a
# media API). It sits beside the permanent /share/:token links (PubliclyShareable) and shares nothing with them.
#
# The token is shown once, when the link is minted; only its SHA-256 digest is stored, so nothing in the database or a
# backup can be turned back into a working URL. The lifetime is mandatory and capped, in the database too.
#
# The token is also kept out of logs and error reports: Middleware::AssetLinkTokenRedactor takes it out of the request
# path before Rails logs ("Started GET", lograge) or Sentry (request URL, transaction name) see it, and
# SentryConfiguration.scrub_request redacts it again on the way out. What is NOT redacted is anything outside this app:
# a reverse proxy's or CDN's access log, and the Referer a visitor's browser sends (the response sets no-referrer).
class AssetLink < ApplicationRecord
  DEFAULT_TTL = 1.hour
  MIN_TTL = 60.seconds
  MAX_TTL = 7.days
  PURPOSE_MAX = 100
  TOKEN_LENGTH = 43
  TOKEN_FORMAT = /\A[A-Za-z0-9_-]{43}\z/
  URL_PATTERN = %r{https?://[^/\s"'<>]+/l/[A-Za-z0-9_-]{43}}
  REDACTED = "[redacted link]"
  # What a provider can echo of a link: URL-encoded in a query string (%2F), JSON-escaped by PHP (\/), or cut short by
  # a truncated excerpt (at least 20 characters of the token are enough to be a secret worth hiding).
  SEPARATOR = '(?:\\\\?/|%2F)'
  TOLERANT_PATTERN = Regexp.new(
    "(?:https?(?::|%3A)#{SEPARATOR}#{SEPARATOR}(?:[A-Za-z0-9._-]|:|%3A)+)?#{SEPARATOR}l#{SEPARATOR}[A-Za-z0-9_-]{20,43}",
    Regexp::IGNORECASE
  )

  belongs_to :company
  belongs_to :project
  belongs_to :asset, optional: true
  belongs_to :workflow_run_asset, optional: true
  belongs_to :created_by, class_name: "User", optional: true
  belongs_to :revoked_by, class_name: "User", optional: true
  belongs_to :step_run, optional: true

  validates :token_digest, :expires_at, presence: true
  validates :purpose, presence: true, length: { maximum: PURPOSE_MAX }
  validate :one_target
  validate :target_belongs_to_project, on: :create

  scope :live, -> { where(revoked_at: nil).where("expires_at > ?", Time.current) }

  class << self
    # Returns [link, url]. The url is the only place the token ever appears.
    def mint!(target:, purpose:, ttl:, created_by:, step_run: nil, project: nil)
      run_project = step_run&.workflow_run&.project
      raise ArgumentError, "the step run belongs to another project" if run_project && project && project != run_project

      project = run_project || project || project_of(target)
      raise ActiveRecord::RecordInvalid, unprojected unless project

      token = SecureRandom.urlsafe_base64(32)
      now = Time.current
      link = transaction do
        created = create!(
          company_id: project.company_id, project: project, step_run: step_run, created_by: created_by,
          asset: (target if target.is_a?(Asset)), workflow_run_asset: (target if target.is_a?(WorkflowRunAsset)),
          purpose: purpose.to_s.squish.truncate(PURPOSE_MAX), token_digest: digest(token),
          created_at: now, expires_at: now + clamp_ttl(ttl)
        )
        created.audit!("asset_link.created", user: created_by,
                                             changes: { "purpose" => created.purpose, "expires_at" => created.expires_at.iso8601 })
        created
      end
      [ link, url_for(token) ]
    end

    # A digest lookup on a unique index, so how long it takes says nothing about the token. Every dead case (a
    # malformed token, an unknown one, expired, revoked, a deleted or soft-deleted target) is the same nil.
    def find_live(token)
      return unless token.is_a?(String) && token.match?(TOKEN_FORMAT)

      link = live.find_by(token_digest: digest(token))
      link if link&.target_available?
    end

    def digest(token) = Digest::SHA256.hexdigest(token.to_s)

    def url_for(token)
      Rails.application.routes.url_helpers.public_asset_link_url(
        token: token, host: Settings.domain, protocol: Settings.protocol
      )
    end

    # Strings, and the strings inside hashes and arrays. A link URL is a credential: it must not outlive its use in a
    # record that people or logs can read.
    def redact(value)
      case value
      when String then value.gsub(TOLERANT_PATTERN, REDACTED)
      when Hash then value.to_h { |key, v| [ redact(key), redact(v) ] }
      when Array then value.map { |v| redact(v) }
      else value
      end
    end

    # Ends links for good (they are not un-revoked when a file is restored).
    def revoke_all!(links)
      links = links.live if links.respond_to?(:live)
      links.each { |link| link.revoke!(by: nil) }
    end

    private

    def unprojected
      new.tap { |link| link.errors.add(:base, "needs a project") }
    end

    def clamp_ttl(ttl)
      return DEFAULT_TTL if ttl.nil?

      ttl.to_i.clamp(MIN_TTL.to_i, MAX_TTL.to_i).seconds
    end

    def project_of(target)
      case target
      when Asset then target.scope if target.scope_type == "Project"
      when WorkflowRunAsset then target.workflow_run.project
      end
    end
  end

  def target = asset || workflow_run_asset

  def live?
    revoked_at.nil? && expires_at > Time.current && target_available?
  end

  def revoke!(by:)
    return if revoked_at

    transaction do
      update!(revoked_at: Time.current, revoked_by: by)
      audit!("asset_link.revoked", user: by)
    end
  end

  # One atomic UPDATE rather than a read-modify-write, so concurrent fetches neither lose counts nor queue behind a
  # row lock held across the request.
  def record_fetch!(ip:)
    now = Time.current
    self.class.where(id: id).update_all([ "fetch_count = fetch_count + 1, last_fetched_at = ?", now ])
    audit!("asset_link.fetched", remote_address: ip, changes: { "ip" => ip })
  end

  # False once the file is gone, deleted or moved out of the project the link was minted for.
  def target_available?
    if asset
      asset.deleted_at.nil? && asset.status == "active" && asset_in_project?
    elsif workflow_run_asset
      run = workflow_run_asset.workflow_run
      run.project_id == project_id && run.project.company_id == company_id
    else
      false
    end
  end

  def serve_attributes
    file = target.shared_file
    return unless file

    { file: file, type: target.shared_content_type.presence || "application/octet-stream",
      filename: File.basename(target.name) }
  end

  def audit!(action, user: nil, remote_address: nil, changes: {})
    Audit.create!(auditable: self, associated: project, user: user, username: user&.email, action: action,
                  remote_address: remote_address, audited_changes: changes,
                  comment: "#{action} #{purpose}".truncate(255))
  end

  private

  def asset_in_project?
    return false unless asset.company_id == company_id

    if asset.scope_type == "Project"
      asset.scope_id == project_id
    else
      asset.scope_type == "Company"
    end
  end

  def one_target
    errors.add(:base, "must link exactly one file") unless [ asset_id, workflow_run_asset_id ].one?
  end

  def target_belongs_to_project
    return unless project && target
    return if target.is_a?(Asset) && target.deleted_at.nil? && asset.status == "active" && asset_in_project? &&
              asset.company_id == project.company_id
    return if target.is_a?(WorkflowRunAsset) && workflow_run_asset.workflow_run.project_id == project_id

    errors.add(:base, "file does not belong to this project")
  end
end
