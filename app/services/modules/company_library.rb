# frozen_string_literal: true

module Modules
  # The blocks of the company's own newest installable packages, with what this project already has of them. Scoped to the
  # project's company only: another company's packages are never read, counted or offered.
  class CompanyLibrary
    LIMIT = 200
    KINDS = %w[module api].freeze
    PUBLISHED_HERE = "This block was published from this project."
    NOT_WRITABLE = "You can't add resources to this project."
    NOT_ADDABLE = "Only action and composite blocks can be added as steps."

    Result = Data.define(:entries, :truncated)
    Entry = Data.define(:key, :manifest, :package_version, :state, :installed_version, :install_id, :used_by, :available, :unavailable_reason)

    def initialize(project:, user:, limit: LIMIT)
      @project = project
      @user = user
      @limit = limit
    end

    def call
      versions = PackageVersion.newest_installable([ @project.company_id ]).where(kind: KINDS).order(:slug, :version).to_a.select(&:installable?)
      installs = live_installs
      used_by = used_by_counts
      writable = writable?
      entries = []
      truncated = false

      states = {}
      versions.each do |version|
        blocks_of(version).each do |manifest|
          if entries.size >= @limit
            truncated = true
            break
          end
          package = [ version.namespace, version.slug ]
          states[package] ||= state_of(installs[package])
          entries << entry(version, manifest, states[package], used_by.fetch(package, 0), writable)
        end
        break if truncated
      end

      Result.new(entries: entries, truncated: truncated)
    end

    private

    def blocks_of(version)
      package = version.to_package
      entries = package.modules
      raise TypeError, "modules entries are not objects" unless entries.all?(Hash)

      entries.select { |entry| entry["kind"] == "block" }.filter_map do |entry|
        package.module_manifest(entry)
      rescue Manifest::Invalid
        nil
      end
    rescue StandardError => e
      Rails.logger.warn("Company package #{version.ref} is malformed and was left out of the block library (#{e.class})")
      []
    end

    def entry(version, manifest, (state, install_id, installed_version), used_by, writable)
      reason = if version.source_project_id == @project.id then PUBLISHED_HERE
      elsif !writable then NOT_WRITABLE
      elsif !%w[action composite].include?(manifest.executor) then NOT_ADDABLE
      end
      Entry.new(key: manifest.key, manifest: manifest, package_version: version, state: state, installed_version: installed_version,
                install_id: install_id, used_by: used_by, available: reason.nil?, unavailable_reason: reason)
    end

    # "revoked" is an install of a version its publisher revoked: it must not read as a healthy install, and the Upgrader
    # never upgrades it in place.
    def state_of(install)
      return [ "available", nil, nil ] unless install
      return [ "revoked", install.id, install.version ] if install.package_version.revocation_kind == "revoked"
      return [ "update_available", install.id, install.version ] if Packages::Upgrader.available(install)

      [ "installed", install.id, install.version ]
    end

    def live_installs
      TemplateInstall.where(project: @project, uninstalled_at: nil).joins(:package_version)
                     .where(package_versions: { company_id: @project.company_id }).includes(:package_version, :project)
                     .order(:version).index_by { |install| [ install.namespace, install.slug ] }
    end

    def used_by_counts
      TemplateInstall.where(uninstalled_at: nil).joins(:package_version, :project)
                     .where(package_versions: { company_id: @project.company_id }, projects: { company_id: @project.company_id, state: %w[active paused] })
                     .group(:namespace, :slug).distinct.count(:project_id)
    end

    def writable?
      context = ProjectContext.new(@user, {}, project: @project)
      Web::Company::TemplateInstallsPolicy.new(context, nil).install_into_project?
    end
  end
end
