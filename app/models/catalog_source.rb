# frozen_string_literal: true

class CatalogSource < ApplicationRecord
  STATUSES = %w[active suspended].freeze
  REPOSITORY_FORMAT = %r{\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}\z}

  belongs_to :created_by, class_name: "User", optional: true

  validates :namespace, presence: true, uniqueness: true, format: { with: Templates::Package::NAME_FORMAT }
  validates :repository, presence: true, format: { with: REPOSITORY_FORMAT }
  validates :branch, presence: true
  validates :status, inclusion: { in: STATUSES }
  validates :suspension_reason, presence: true, if: :suspended?
  validate :repository_has_no_dot_segments
  validate :namespace_is_unclaimed, on: :create

  scope :active, -> { where(status: "active") }

  def active? = status == "active"

  def suspended? = status == "suspended"

  private

  def repository_has_no_dot_segments
    errors.add(:repository, "is invalid") if repository.to_s.split("/").any? { |part| part.match?(/\A\.+\z/) }
  end

  def namespace_is_unclaimed
    return if namespace.blank?

    errors.add(:namespace, "is already used by the catalog") if PackageVersion.public_catalog.exists?(namespace: namespace) || CatalogNamespace.exists?(name: namespace)
  end
end
