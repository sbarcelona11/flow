# frozen_string_literal: true

# ApiOperation — one call a connector offers: method, path template and the
# schema of the arguments it takes, grouped as `path`, `query` and `body`.
class ApiOperation < ApplicationRecord
  METHODS = %w[GET POST PUT PATCH DELETE].freeze
  NAME_FORMAT = /\A[a-z][a-z0-9_]{0,63}\z/
  PATH_MAX = 512
  PATH_FORMAT = %r{\A/(?:[A-Za-z0-9._~!$&'()*+,;=:@-]|%[0-9A-Fa-f]{2}|\{[A-Za-z_][A-Za-z0-9_]*\}|/)*\z}
  PLACEHOLDER = /\{([^{}]*)\}/
  ARGUMENT_GROUPS = %w[path query body].freeze

  belongs_to :api_connector
  include Authored
  include PackageProvenance

  validates :name, presence: true, format: { with: NAME_FORMAT, allow_blank: true }
  validates :name, uniqueness: { scope: :api_connector_id }
  validates :http_method, inclusion: { in: METHODS }
  validates :effect, inclusion: { in: Step::ACTION_EFFECTS }
  validate :effect_not_below_minimum
  validates :cost_cents, numericality: { only_integer: true, in: 0..Budgets::MAX_CENTS }, allow_nil: true
  validate :cost_cents_is_readable
  validates :unit_cost_cents, numericality: { only_integer: true, in: 0..Budgets::MAX_CENTS }, allow_nil: true
  validate :path_template
  validate :input_schema_shape
  validate :async_section
  validate :pagination_section
  validate :response_files_section
  validate :unit_cost_section

  scope :enabled, -> { where(enabled: true) }

  # Clients sent `method` before the column became `http_method`; accepted until the next release.
  def self.with_legacy_method(attributes)
    legacy = attributes.delete("method")
    attributes["http_method"] ||= legacy if legacy
    attributes
  end

  def self.minimum_effect_for(http_method) = Packages::ConnectorRules.minimum_effect(http_method)

  def self.path_errors(value) = Packages::ConnectorRules.path_errors(value)

  def minimum_effect
    self.class.minimum_effect_for(http_method)
  end

  def async? = async_config.present?

  def paginated? = pagination_config.present?

  def response_file? = response_file.present?

  def response_file = Packages::ResponseFileRules.field(response_files)

  def response_file_summary = Packages::ResponseFileRules.summary(response_files)

  def result_hosts = Packages::AsyncRules.result_hosts(async_config)

  def async_summary
    return unless async?

    { deadline_seconds: Packages::AsyncRules.deadline_seconds(async_config), result_hosts: result_hosts,
      result_kind: async_config.dig("result", "result_url_path") ? "file" : "inline",
      content_types: Array(async_config.dig("result", "content_types")) }
  end

  def placeholders
    path.to_s.scan(PLACEHOLDER).flatten
  end

  private

  # Only nil means "not declared": a value the integer type cannot read must not be cast to nil, and
  # false must not be cast to a declared cost of 0.
  def cost_cents_is_readable
    raw = cost_cents_before_type_cast
    return unless raw == false || (cost_cents.nil? && !raw.nil?)

    errors.add(:cost_cents, "must be an integer")
  end

  def effect_not_below_minimum
    Packages::ConnectorRules.effect_floor_errors(http_method, effect).each { |message| errors.add(:effect, message) }
  end

  def path_template
    self.class.path_errors(path).each { |message| errors.add(:path, message) }
  end

  def unit_cost_section
    Packages::ConnectorRules.unit_pairing_errors(unit_cost_cents_before_type_cast, quantity_path).each do |attribute, message|
      errors.add(attribute, message)
    end
  end

  def async_section
    return if async_config.nil?

    Packages::AsyncRules.errors(async_config, http_method: http_method).each { |message| errors.add(:async_config, message) }
  end

  def pagination_section
    return if pagination_config.nil?

    Packages::PaginationRules.errors(pagination_config, effect: effect, async: async?).each { |message| errors.add(:pagination_config, message) }
  end

  def response_files_section
    return if response_files.nil?

    Packages::ResponseFileRules.errors(response_files, async: async?, pagination: paginated?, http_method: http_method).each { |message| errors.add(:response_files, message) }
  end

  def input_schema_shape
    Packages::ConnectorRules.input_schema_errors(input_schema, path).each { |attribute, message| errors.add(attribute, message) }
  end
end
