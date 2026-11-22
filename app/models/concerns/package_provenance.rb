# frozen_string_literal: true

# A row an install created from a package. `package_revoked_at` is set when that package version is revoked, and a
# row that carries it stays disabled; the DB check `*_package_revoked_disabled` says the same for a direct write.
module PackageProvenance
  extend ActiveSupport::Concern

  included do
    belongs_to :template_install, optional: true

    validate :revoked_package_is_never_enabled
  end

  def package_revoked? = package_revoked_at.present?

  private

  def revoked_package_is_never_enabled
    errors.add(:enabled, "can't be enabled after the package was revoked") if enabled? && package_revoked?
  end
end
