# frozen_string_literal: true

module Packages
  # Where a block of a project is shared in the company catalog and who uses it. Reads the project's company only.
  class BlockSharing
    ORIGINS = %w[web builder].freeze
    NOT_MADE_HERE = "Only a block made in this project can be shared."
    NOT_READY = "Review and enable the block before sharing it."
    SCAN_LIMIT = 200

    def self.for(definition:, user:) = new(definition: definition, user: user).call

    def initialize(definition:, user:)
      @definition = definition
      @user = user
      @project = definition.scope
      @company = @project.company
    end

    def call
      package, entry = shared_entry
      {
        shareable: reason.nil?, reason: reason,
        package: package && { slug: package.slug, name: package.name, ref: package.ref, latest_version: package.version,
                              revocation_kind: package.revocation_kind },
        shared_this_version: entry.present? && entry["ref"].end_with?("@#{@definition.version}"),
        used_by_count: package ? used_by_projects.count : 0,
        used_by: package ? accessible_names : [],
        connector_ids: connector_ids
      }
    end

    private

    def reason
      @reason ||= if @definition.template_install_id || !ORIGINS.include?(@definition.origin) || @definition.package_revoked? then NOT_MADE_HERE
      elsif !@definition.reviewed? || !@definition.enabled? then NOT_READY
      end
    end

    def shared_entry
      prefix = "#{@company.slug}/#{@definition.slug}@"
      PackageVersion.for_company(@company).where(source_project_id: @project.id).order(version: :desc).limit(SCAN_LIMIT).each do |package|
        entry = Array(package.definition["modules"]).find { |item| item.is_a?(Hash) && item["kind"] == "block" && item["ref"].to_s.start_with?(prefix) }
        return [ package, entry ] if entry
      end
      nil
    end

    def used_by_projects
      @used_by_projects ||= begin
        package = shared_entry.first
        Project.where(company_id: @company.id, state: %w[active paused], id: TemplateInstall.where(uninstalled_at: nil, namespace: package.namespace, slug: package.slug)
                                                                                         .joins(:package_version).where(package_versions: { company_id: @company.id })
                                                                                         .select(:project_id))
      end
    end

    def accessible_names
      used_by_projects.merge(Project.for_user(@user)).pluck(:name).sort
    end

    def connector_ids
      connection = @definition.bound_connection
      return [] unless connection.is_a?(ApiConnector) && connection.enabled? && connection.reviewed_at && connection.template_install_id.nil? && !connection.package_revoked?

      [ connection.id ]
    end
  end
end
