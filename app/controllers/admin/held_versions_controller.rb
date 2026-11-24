# frozen_string_literal: true

module Admin
  # Versions a partner source published that wait for an administrator before they reach the catalog.
  class HeldVersionsController < Admin::ApplicationController
    def index
      @entries = PackageVersion.held.order(:namespace, :slug, :version).map { |version| entry_for(version) }

      render layout: "administrate/application"
    end

    def approve
      version = PackageVersion.held.find(params[:id])
      Templates::VersionReview.approve!(version, by: true_user)
      audit!(version, "package_version_approved", "#{true_user.email} approved #{version.ref}")
      redirect_to admin_held_versions_path, notice: "#{version.ref} approved.", status: :see_other
    rescue ArgumentError, ActiveRecord::RecordInvalid => e
      redirect_to admin_held_versions_path, alert: e.message, status: :see_other
    end

    def reject
      version = PackageVersion.held.find(params[:id])
      note = params[:note].to_s.strip
      return redirect_to(admin_held_versions_path, alert: "A note is required to reject a version.", status: :see_other) if note.empty?

      Templates::VersionReview.reject!(version, by: true_user, note: note)
      audit!(version, "package_version_rejected", "#{true_user.email} rejected #{version.ref}: #{note}")
      redirect_to admin_held_versions_path, notice: "#{version.ref} rejected.", status: :see_other
    rescue ArgumentError, ActiveRecord::RecordInvalid => e
      redirect_to admin_held_versions_path, alert: e.message, status: :see_other
    end

    private

    Entry = Data.define(:version, :permissions, :previous, :diff)

    def entry_for(version)
      package = version.to_package
      previous = PackageVersion.public_catalog.approved
                               .where(namespace: version.namespace, slug: version.slug).where(version: ...version.version)
                               .order(version: :desc).first
      permissions = Packages::Permissions.for([ { version: version, package: package } ], name_map: {}, project: nil)
      Entry.new(version: version, permissions: permissions, previous: previous,
                diff: previous ? Packages::DefinitionDiff.between(previous, version) : nil)
    end

    def audit!(version, action, comment)
      Audit.create!(auditable: version, action: action, comment: comment, user: true_user, audited_changes: {},
                    remote_address: request.remote_ip, request_uuid: request.uuid)
    end
  end
end
