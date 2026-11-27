# frozen_string_literal: true

module Packages
  # Where a block of a project is shared in the company catalog and who uses it. Reads the project's company only.
  class BlockSharing
    ORIGINS = %w[web builder].freeze
    NOT_MADE_HERE = "Only a block made in this project can be shared."
    NOT_READY = "Review and enable the block before sharing it."
    REVOKED = "This block was revoked by its publisher, so it can't be shared again."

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
                              revocation_kind: package.revocation_kind, contents: contents(package) },
        shared_this_version: entry.present? && entry["ref"].end_with?("@#{@definition.version}"),
        used_by_count: package ? used_by_projects.count : 0,
        used_by: package ? accessible_names : [],
        connector_ids: connector_ids
      }
    end

    private

    def reason
      @reason ||= if @definition.package_revoked? then REVOKED
      elsif @definition.template_install_id || !ORIGINS.include?(@definition.origin) then NOT_MADE_HERE
      elsif !@definition.reviewed? || !@definition.enabled? then NOT_READY
      end
    end

    # Every package published from this project is looked at, reading only the block entries: the newest one that holds
    # this slug is the one it is shared as, and within it the entry of this block's own version wins.
    def shared_entry
      return @shared_entry if defined?(@shared_entry)

      prefix = "#{@company.slug}/#{@definition.slug}@"
      best = nil
      PackageVersion.for_company(@company).where(source_project_id: @project.id)
                    .select(:id, :namespace, :slug, :version, :name, :revocation_kind, :created_at, Arel.sql("definition -> 'modules' AS module_entries"))
                    .find_each do |package|
        entries = Array(package.module_entries).select { |item| item.is_a?(Hash) && item["kind"] == "block" && item["ref"].to_s.start_with?(prefix) }
        next if entries.empty?

        best = [ package, entries ] if best.nil? || [ package.created_at, package.id ] > [ best[0].created_at, best[0].id ]
      end
      @shared_entry = best && [ best[0], best[1].find { |item| item["ref"].end_with?("@#{@definition.version}") } || best[1].first ]
    end

    def contents(package)
      definition = PackageVersion.where(id: package.id).pick(:definition).to_h
      names = ->(section) { Array(definition[section]).filter_map { |item| item["name"].presence if item.is_a?(Hash) }.sort }
      blocks = Array(definition["modules"]).filter_map { |item| item["ref"].to_s if item.is_a?(Hash) && item["kind"] == "block" }
      { blocks: blocks.sort, connectors: names.call("api_connectors"), workflows: names.call("workflows") }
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
