# frozen_string_literal: true

module Admin
  # Versions a partner source published that wait for an administrator before they reach the catalog.
  class HeldVersionsController < Admin::ApplicationController
    QUEUE_LIMIT = 50
    DIFF_ROWS_LIMIT = 200

    def index
      scope = PackageVersion.awaiting_review
      @total = scope.count
      versions = scope.order(:namespace, :slug, :version).limit(QUEUE_LIMIT).to_a
      @rows = versions.map { |version| Row.new(version: version, counts: Packages::FileDiff.counts(previous_of(version), version)) }

      render layout: "administrate/application"
    end

    def show
      version = PackageVersion.awaiting_review.find(params[:id])
      @entry = entry_for(version)

      render layout: "administrate/application"
    end

    def approve
      version = PackageVersion.awaiting_review.find(params[:id])
      review("#{version.ref} approved.") do
        Templates::VersionReview.approve!(version, by: true_user)
        audit!(version, "package_version_approved", "#{true_user.email} approved #{version.ref}")
      end
    end

    def reject
      version = PackageVersion.awaiting_review.find(params[:id])
      note = params[:note].to_s.strip
      return redirect_to(admin_held_versions_path, alert: "A note is required to reject a version.", status: :see_other) if note.empty?

      review("#{version.ref} rejected.") do
        Templates::VersionReview.reject!(version, by: true_user, note: note)
        audit!(version, "package_version_rejected", "#{true_user.email} rejected #{version.ref}: #{note}")
      end
    end

    private

    Row = Data.define(:version, :counts)
    Entry = Data.define(:version, :permissions, :previous, :diff, :hidden_diff_rows, :files)

    def review(notice)
      failure = nil
      begin
        PackageVersion.transaction { yield }
      rescue ArgumentError, ActiveRecord::RecordInvalid => e
        failure = e.message
      end
      redirect_to admin_held_versions_path, failure ? { alert: failure, status: :see_other } : { notice: notice, status: :see_other }
    end

    def previous_of(version)
      PackageVersion.public_catalog.approved
                    .where(namespace: version.namespace, slug: version.slug).where(version: ...version.version)
                    .order(version: :desc).first
    end

    def readable_package(version)
      files = version.files.filter_map do |name, file|
        [ name, Base64.strict_decode64(file.fetch("base64")) ]
      rescue ArgumentError, KeyError
        nil
      end
      Templates::Package.new(definition: version.definition, files: files.to_h)
    end

    def entry_for(version)
      previous = previous_of(version)
      permissions = Packages::Permissions.for([ { version: version, package: readable_package(version) } ], name_map: {}, project: nil)
      diff = previous ? Packages::DefinitionDiff.between(previous, version) : nil
      Entry.new(version: version, permissions: permissions, previous: previous, diff: diff&.first(DIFF_ROWS_LIMIT),
                hidden_diff_rows: [ (diff&.size || 0) - DIFF_ROWS_LIMIT, 0 ].max, files: Packages::FileDiff.between(previous, version))
    end

    def audit!(version, action, comment)
      Audit.create!(auditable: version, action: action, comment: comment, user: true_user, audited_changes: {},
                    remote_address: request.remote_ip, request_uuid: request.uuid)
    end
  end
end
