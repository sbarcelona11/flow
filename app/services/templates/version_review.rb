# frozen_string_literal: true

module Templates
  # An administrator's decision on a version a partner source held for review. The head (`catalog_templates`) follows
  # the highest approved version, so approving is the only place besides CatalogSync that moves it.
  class VersionReview
    def self.approve!(version, by:)
      CatalogTemplate.transaction do
        version.lock!
        refuse_unreviewable!(version)
        version.approve!(by: by)
        promote_head(version)
      end
      version
    end

    def self.reject!(version, by:, note:)
      version.reject!(by: by, note: note)
    end

    def self.refuse_unreviewable!(version)
      raise ArgumentError, "a revoked version cannot be approved" if version.revoked?
      return unless CatalogSource.exists?(namespace: version.namespace, status: "suspended")

      raise ArgumentError, "the source of #{version.namespace} is suspended"
    end

    def self.promote_head(version)
      head = CatalogTemplate.find_by(namespace: version.namespace, slug: version.slug)
      return if head && version.version < head.version

      row = head || CatalogTemplate.new
      row.assign_package(version.to_package, commit_sha: version.commit_sha, synced_at: Time.current)
      row.assign_attributes(revoked_at: nil, revocation_reason: nil)
      row.save!
    end

    private_class_method :refuse_unreviewable!, :promote_head
  end
end
