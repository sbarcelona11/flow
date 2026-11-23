# frozen_string_literal: true

module Packages
  # Disables what a revoked package version installed (C15): every connector, operation, module and MCP server of every
  # install of it that is not uninstalled, one transaction per install, with a `package.revoked` audit per install.
  # Enqueued by a private revoke, and for every revoked version by each hourly Templates::CatalogSync, so a lost or
  # failed sweep runs again. Safe to run again: stamped rows are skipped, and an install is audited once. Runs do not
  # wait for it: Packages::RevocationCheck reads the version's revocation itself.
  class RevocationSweepJob < ApplicationJob
    queue_as :default

    BATCH = 100
    MAX_IDS = 1_000
    MODELS = [ ApiConnector, ApiOperation, ModuleDefinition, MCPServer ].freeze

    retry_on StandardError, wait: :polynomially_longer, attempts: 5

    def perform(package_version_ids)
      PackageVersion.where(id: Array(package_version_ids).first(MAX_IDS), revocation_kind: "revoked").find_each do |version|
        installs_of(version).find_each(batch_size: BATCH) { |install| sweep(install, version) }
      end
    end

    private

    # A private version can only have been installed in its own company; the join keeps a stray row from widening that.
    def installs_of(version)
      scope = TemplateInstall.where(package_version_id: version.id, uninstalled_at: nil).includes(:project)
      version.private? ? scope.joins(:project).where(projects: { company_id: version.company_id }) : scope
    end

    def sweep(install, version)
      now = Time.current
      TemplateInstall.transaction do
        install.lock!
        disabled = MODELS.to_h do |model|
          [ model.name, model.where(template_install_id: install.id, package_revoked_at: nil)
                             .update_all(enabled: false, package_revoked_at: now, updated_at: now) ]
        end
        next if disabled.values.sum.zero? && Audit.exists?(auditable: install, action: "package.revoked")

        Audit.create!(
          auditable: install, associated: install.project, user: version.revoked_by, username: version.revoked_by&.email || "system",
          action: "package.revoked",
          audited_changes: { "ref" => version.ref, "digest" => version.package_digest, "reason" => version.revocation_reason,
                             "disabled" => disabled },
          comment: "#{version.ref} was revoked by its publisher"
        )
      end
    end
  end
end
