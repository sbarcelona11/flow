# frozen_string_literal: true

# ApiConnector — a REST API a project's action steps can call. Project-scoped.
#
# Secrets are never stored here: `auth_config` names the Config Items that hold
# them, resolved at call time.
class ApiConnector < ApplicationRecord
  AUTH_TYPES = %w[none bearer api_key_header api_key_query basic oauth2].freeze
  ITEM_NAME = /\A[A-Z][A-Z0-9_]*\z/
  HEADER_NAME = /\A[A-Za-z0-9-]+\z/
  QUERY_PARAM = /\A[A-Za-z0-9_.-]+\z/
  CREDENTIAL_HEADER = /\A(authorization|proxy-authorization|cookie|set-cookie)\z|(key|token|secret)\z/i
  TRANSPORT_HEADER = /\A(host|content-length|transfer-encoding|connection)\z/i
  FRAMING_HEADER = /\A(accept-encoding|content-type|accept|te|upgrade|expect|keep-alive|trailer)\z/i

  belongs_to :scope, polymorphic: true
  include TenantColumns
  include Archivable
  include Authored
  include PackageProvenance

  before_validation :strip_trailing_slash
  before_update :forget_oauth_credentials, if: :oauth_identity_changed?
  after_update :forget_oauth_credentials, if: :lost_connectability?

  has_many :api_operations, dependent: :destroy
  has_many :oauth_credentials, dependent: :delete_all

  validates :name, presence: true
  validates :name, uniqueness: { scope: %i[scope_type scope_id], conditions: -> { where(archived_at: nil) },
                                 message: "already exists in this project" }
  validates :scope_type, inclusion: { in: %w[Project], message: "must be a project" }
  validates :auth_type, inclusion: { in: AUTH_TYPES }
  validates :base_url, presence: true
  validate :base_url_shape, if: -> { new_record? || will_save_change_to_base_url? }
  validate :base_url_safety, if: -> { base_url.present? && (new_record? || will_save_change_to_base_url?) }
  validate :auth_config_shape
  validate :oauth_urls_safety, if: -> { auth_type == "oauth2" && (new_record? || will_save_change_to_auth_config?) }
  validate :default_headers_are_not_credentials
  validate :rate_limit_shape

  scope :for_project, ->(project) { unarchived.where(scope_type: "Project", scope_id: project.id) }
  scope :connectable, -> { unarchived.where(rejected_at: nil, package_revoked_at: nil).where.not(reviewed_at: nil) }
  scope :enabled, -> { where(enabled: true) }

  def host
    URI.parse(base_url.to_s).host.to_s
  rescue URI::InvalidURIError
    ""
  end

  def rate_limit_budget
    config = rate_limit.to_h.stringify_keys
    return if config.empty?

    Connectors::RateLimit.new(key: "api_connector:#{id}", requests: config["requests"], per_seconds: config["per_seconds"],
                              concurrency: config["concurrency"])
  end

  def connectable? = !archived? && reviewed? && !rejected? && !package_revoked?

  def oauth_identity = Packages::ConnectorRules.oauth_identity(auth_type, auth_config, base_url)

  def self.ransackable_attributes(_auth_object = nil)
    %w[name auth_type enabled created_at updated_at]
  end

  def self.ransackable_associations(_auth_object = nil)
    []
  end

  private

  def oauth_identity_changed?
    Packages::ConnectorRules.oauth_binding(auth_type, auth_config, base_url) !=
      Packages::ConnectorRules.oauth_binding(auth_type_was, auth_config_was, base_url_was)
  end

  def lost_connectability?
    !connectable? && (saved_changes.keys & %w[archived_at reviewed_at rejected_at package_revoked_at]).any?
  end

  def forget_oauth_credentials
    oauth_credentials.delete_all
  end

  def strip_trailing_slash
    self.base_url = base_url.sub(%r{/+\z}, "") if base_url.is_a?(String)
  end

  def base_url_shape
    Packages::ConnectorRules.base_url_shape_errors(base_url).each { |message| errors.add(:base_url, message) }
  end

  def base_url_safety
    UrlSafetyValidator.errors_for(base_url, require_https: true).each { |message| errors.add(:base_url, message) }
  end

  def auth_config_shape
    Packages::ConnectorRules.auth_config_errors(auth_type, auth_config).each { |message| errors.add(:auth_config, message) }
  end

  def oauth_urls_safety
    return unless auth_config.is_a?(Hash)

    %w[token_url authorization_url].each do |key|
      url = auth_config[key]
      next unless url.is_a?(String) && url.present?

      UrlSafetyValidator.errors_for(url, require_https: true).each do |message|
        errors.add(:auth_config, "#{key} #{message}")
      end
    end
  end

  def rate_limit_shape
    Packages::ConnectorRules.rate_limit_errors(rate_limit).each { |message| errors.add(:rate_limit, message) }
  end

  def default_headers_are_not_credentials
    Packages::ConnectorRules.default_header_errors(default_headers).each { |message| errors.add(:default_headers, message) }
  end
end
