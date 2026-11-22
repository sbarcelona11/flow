# frozen_string_literal: true

# One install of a catalog template into a project: which reviewed package
# (slug, version, commit, digest) went where, and who installed it. A project
# can hold several installs. Workflows, agents and the other copies are ordinary
# project resources from then on (design D4); the connectors, operations and
# modules an install created point back at it (PackageProvenance).
class TemplateInstall < ApplicationRecord
  belongs_to :project
  belongs_to :installed_by, class_name: "User", optional: true
  belongs_to :package_version, optional: true
  belongs_to :required_by, class_name: "TemplateInstall", optional: true
  belongs_to :upgraded_from, class_name: "TemplateInstall", optional: true
  belongs_to :uninstalled_by, class_name: "User", optional: true
  has_many :setup_items, -> { order(:position, :id) }, class_name: "TemplateSetupItem", dependent: :delete_all,
                                                        inverse_of: :template_install

  validates :namespace, :slug, :package_digest, :idempotency_key, presence: true
  validates :commit_sha, presence: true, unless: :package_version_id?
  validates :version, numericality: { only_integer: true, greater_than: 0 }
  validates :idempotency_key, uniqueness: { scope: :installed_by_id }

  def catalog_template = CatalogTemplate.find_by(namespace: namespace, slug: slug)

  def identifier = "#{namespace}/#{slug}"
end
