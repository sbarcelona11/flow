# frozen_string_literal: true

module CatalogSources
  # Suspending withdraws a partner namespace everywhere at once: every version (held and rejected ones too) is revoked,
  # the head row is revoked, and installed copies are disabled by the revocation sweep. Reactivating only lets the
  # source sync again; a revocation is never lifted.
  class Suspension
    def self.suspend!(source, reason:, by:)
      ids = []
      CatalogSource.transaction do
        source.update!(status: "suspended", suspended_at: Time.current, suspension_reason: reason)
        PackageVersion.public_catalog.where(namespace: source.namespace).find_each do |version|
          version.revoke!(kind: "revoked", reason: reason, by: by)
          ids << version.id
        end
        CatalogTemplate.where(namespace: source.namespace, revoked_at: nil)
                       .update_all(revoked_at: Time.current, revocation_reason: reason, updated_at: Time.current)
      end
      ids.each_slice(Packages::RevocationSweepJob::MAX_IDS) { |slice| Packages::RevocationSweepJob.perform_later(slice) }
      source
    end

    def self.reactivate!(source)
      source.update!(status: "active", suspended_at: nil, suspension_reason: nil)
      source
    end
  end
end
