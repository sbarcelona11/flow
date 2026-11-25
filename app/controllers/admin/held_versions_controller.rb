# frozen_string_literal: true

module Admin
  # Versions a partner source published that wait for an administrator before they reach the catalog.
  class HeldVersionsController < Admin::ApplicationController
    QUEUE_LIMIT = 50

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
      review(version, "#{version.ref} approved.") do
        Templates::VersionReview.approve!(version, by: true_user)
        audit!(version, "package_version_approved", "#{true_user.email} approved #{version.ref}")
      end
    end

    def reject
      version = PackageVersion.awaiting_review.find(params[:id])
      note = params[:note].to_s.strip
      return redirect_to(admin_held_version_path(version), alert: "A note is required to reject a version.", status: :see_other) if note.empty?

      review(version, "#{version.ref} rejected.") do
        Templates::VersionReview.reject!(version, by: true_user, note: note)
        audit!(version, "package_version_rejected", "#{true_user.email} rejected #{version.ref}: #{note}")
      end
    end

    private

    Row = Data.define(:version, :counts)
    Entry = Data.define(:version, :permissions, :previous, :definition, :contents, :runs_third_party_images, :files)

    def review(version, notice)
      failure = nil
      begin
        PackageVersion.transaction { yield }
      rescue ArgumentError, ActiveRecord::RecordInvalid => e
        failure = e.message
      end
      if failure
        redirect_to admin_held_version_path(version), alert: failure, status: :see_other
      else
        redirect_to admin_held_versions_path, notice: notice, status: :see_other
      end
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
      package = readable_package(version)
      permissions = Packages::Permissions.for([ { version: version, package: package } ], name_map: {}, project: nil)
      budget = Packages::FileDiff::Budget.new(Packages::FileDiff::TOTAL_CELL_BUDGET)
      Entry.new(version: version, permissions: permissions, previous: previous,
                definition: Packages::FileDiff.definition_between(previous, version, budget: budget),
                contents: Templates::Presenter.review_contents(package), runs_third_party_images: Templates::Presenter.runs_third_party_images?(package),
                files: Packages::FileDiff.between(previous, version, budget: budget, pinned: connector_manifests(package)))
    end

    def connector_manifests(package)
      package.section("mcp_servers").filter_map do |entry|
        Templates::DeclarativeCheck.manifest_path(entry["connector"]) if entry.is_a?(Hash)
      end
    end

    def audit!(version, action, comment)
      Audit.create!(auditable: version, action: action, comment: comment, user: true_user, audited_changes: {},
                    remote_address: request.remote_ip, request_uuid: request.uuid)
    end
  end
end
