# frozen_string_literal: true

module Admin
  # The partner repositories the hourly sync mirrors. Not an Administrate resource: `verified` and the review switch are
  # decided here and nowhere else, and namespace and repository stop being editable once a sync has used them.
  class CatalogSourcesController < Admin::ApplicationController
    before_action :set_source, only: %i[edit update suspend reactivate]

    def index
      @sources = CatalogSource.order(:namespace).to_a
      @held_counts = PackageVersion.held.group(:namespace).count

      render layout: "administrate/application"
    end

    def new
      @source = CatalogSource.new

      render layout: "administrate/application"
    end

    def create
      @source = CatalogSource.new(source_params(locked: false))
      @source.created_by = true_user
      if @source.save
        audit!(@source, "catalog_source_created", "#{true_user.email} added the partner source #{@source.namespace} (#{@source.repository})")
        redirect_to admin_catalog_sources_path, notice: "#{@source.namespace} added.", status: :see_other
      else
        render :new, status: :unprocessable_content, layout: "administrate/application"
      end
    end

    def edit
      render layout: "administrate/application"
    end

    def update
      if @source.update(source_params(locked: identity_locked?))
        audit!(@source, "catalog_source_updated", "#{true_user.email} edited the partner source #{@source.namespace}")
        redirect_to admin_catalog_sources_path, notice: "#{@source.namespace} saved.", status: :see_other
      else
        render :edit, status: :unprocessable_content, layout: "administrate/application"
      end
    end

    def suspend
      reason = params[:reason].to_s.strip
      return redirect_to(admin_catalog_sources_path, alert: "A reason is required to suspend a source.", status: :see_other) if reason.empty?

      CatalogSources::Suspension.suspend!(@source, reason: reason, by: true_user)
      audit!(@source, "catalog_source_suspended", "#{true_user.email} suspended #{@source.namespace}: #{reason}")
      redirect_to admin_catalog_sources_path, notice: "#{@source.namespace} suspended; its versions are revoked.", status: :see_other
    end

    def reactivate
      CatalogSources::Suspension.reactivate!(@source)
      audit!(@source, "catalog_source_reactivated", "#{true_user.email} reactivated #{@source.namespace}")
      redirect_to admin_catalog_sources_path, notice: "#{@source.namespace} reactivated.", status: :see_other
    end

    private

    helper_method :identity_locked?

    def set_source
      @source = CatalogSource.find(params[:id])
    end

    def identity_locked?
      @source.persisted? && (@source.last_synced_at.present? || @source.last_commit_sha.present? ||
                             PackageVersion.exists?(namespace: @source.namespace))
    end

    def source_params(locked:)
      permitted = %i[branch display_name url verified review_required]
      permitted += %i[namespace repository] unless locked
      attributes = params.expect(catalog_source: [ *permitted, :owners ])
      attributes[:owners] = attributes[:owners].to_s.split(/[,\s]+/).compact_blank if attributes.key?(:owners)
      attributes
    end

    def audit!(source, action, comment)
      Audit.create!(auditable: source, action: action, comment: comment, user: true_user, audited_changes: {},
                    remote_address: request.remote_ip, request_uuid: request.uuid)
    end
  end
end
