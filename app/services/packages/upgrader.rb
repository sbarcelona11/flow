# frozen_string_literal: true

module Packages
  # Moves an install of a package with REST connectors and modules to a newer version of the same package (C13). Never
  # automatic: `plan` says what would change, the person confirms its digest on the web, and `apply!` does exactly that
  # plan or nothing.
  #
  # - Modules are versioned rows: the new version's modules are added next to the old ones, and no step moves.
  # - A connector has no version, so it is updated in place, re-stamped as reviewed by the person who confirmed the plan
  #   (the reviewer token only a web controller mints). Operations are matched by name; one that disappears while a
  #   step or a definition still targets it blocks the upgrade, unless the new version has exactly one operation at the
  #   same method and path, which the row becomes (steps keep its id).
  # - Rows the new version adds are proposed with the new install and approved by the caller's block, inside the same
  #   transaction (C11).
  # - A secret never follows a connector to a new host unless the person confirmed that pair; otherwise the connector
  #   reads a new, empty Config Item from then on.
  # - Everything that changes what goes out (a new host, a raised effect, a new secret destination, a removed port a
  #   step uses, an edit of the installed rows that would be replaced) is a callout, and apply needs it acknowledged.
  class Upgrader
    Error = Class.new(StandardError)
    NotAllowed = Class.new(Error)
    PlanChanged = Class.new(Error)
    NotAcknowledged = Class.new(Error)
    class Blocked < Error
      attr_reader :blockers

      def initialize(blockers)
        @blockers = blockers
        super("This upgrade can't be applied: #{blockers.join('; ')}")
      end
    end

    PLAN_CHANGED = "What this upgrade would do changed since you reviewed it. Look at it again before applying it."
    RECORD_ORDER = Templates::Installer::RECORD_ORDER
    OPERATION_FIELDS = %w[http_method path summary description effect input_schema cost_cents unit_cost_cents quantity_path async_config pagination_config response_files].freeze
    CONNECTOR_FIELDS = %w[base_url auth_type default_headers description rate_limit].freeze
    SECRET_KEYS = Rest::SecretBindings::CONFIG_ITEM_KEYS

    Plan = Struct.new(:install, :from, :to, :package, :connectors, :secrets, :modules, :affected_steps, :callouts,
                      :blockers, :reused, :digest, keyword_init: true) do
      def blocked? = blockers.any?
      def confirmations = secrets.select { |secret| secret[:status] == "confirm" }
    end

    Result = Struct.new(:install, :previous, :created_records, :changed_records, :dropped_secrets, keyword_init: true)

    # The newest version an install can move to: same package, same source (public, or this company's catalog), higher
    # and not withdrawn or revoked. nil when there is none or the install can't be upgraded at all.
    def self.available(install)
      return unless upgradable?(install)

      candidates(install).installable.where("version > ?", install.version).order(version: :desc).first
    end

    def self.candidates(install)
      return PackageVersion.none unless install.package_version

      PackageVersion.visible_to(install.project.company).approved
                    .where(namespace: install.namespace, slug: install.slug, company_id: install.package_version.company_id)
    end

    # A revoked install is never upgraded in place: its rows stay revoked, so the way out is uninstall and a new install.
    def self.upgradable?(install)
      install.package_version_id.present? && install.uninstalled_at.nil? && install.package_version.revocation_kind != "revoked" &&
        !TemplateInstall.exists?(upgraded_from_id: install.id)
    end

    def initialize(install:, to:, user:)
      @install = install
      @project = install.project
      @company = @project.company
      @to = to
      @user = user
    end

    def plan(lock: false)
      @lock = lock
      @installed_connectors = @installed_operations = @installed_modules = @taken_items = nil
      @blockers = []
      @callouts = []
      plan = Plan.new(install: @install, from: @install.package_version, to: @to, connectors: [], secrets: [], modules: [],
                      affected_steps: [], callouts: @callouts, blockers: @blockers, reused: {})
      if preconditions_hold? && (package = verified_target)
        plan.package = package
        @old_package = verified_source
        plan.reused = @reused
        plan_installed_rows(plan) if @old_package
      end
      plan.digest = digest(plan)
      plan
    end

    # @param reviewer the reviewer token the web controller minted for the person confirming
    # @param confirmed_digest [String] Plan#digest as the person saw it
    # @param acknowledged [Boolean] the person confirmed the callouts the plan listed
    # @param confirmed_secrets [Array<String>] Plan#secrets ids the person agreed to send to the connector's new host
    # @yield [Result] inside the transaction, to approve Result#created_records; a refusal rolls everything back
    def apply!(reviewer:, confirmed_digest:, acknowledged: false, confirmed_secrets: [])
      raise NotAllowed, "Upgrading a package needs the person's own web session" unless Authoring::Review.reviewer_for?(reviewer, @user)

      ApplicationRecord.transaction do
        @install = TemplateInstall.lock.find(@install.id)
        connectors = ApiConnector.for_project(@project).where(template_install_id: @install.id).order(:id).lock.to_a
        ApiOperation.where(api_connector_id: connectors.map(&:id)).order(:id).lock.to_a
        plan = plan(lock: true)
        raise PlanChanged, PLAN_CHANGED unless ActiveSupport::SecurityUtils.secure_compare(plan.digest, confirmed_digest.to_s)
        raise Blocked, plan.blockers if plan.blocked?
        raise NotAcknowledged, "Confirm the changes this upgrade calls out before applying it" if plan.callouts.any? && !acknowledged

        result = Apply.new(self, plan, reviewer, Array(confirmed_secrets).map(&:to_s), @user).call
        yield result if block_given?
        result
      end
    end

    # ---- what the plan reads -------------------------------------------------

    attr_reader :project, :old_package

    def installed_connectors = @installed_connectors ||= ApiConnector.for_project(@project).where(template_install_id: @install.id).order(:id).to_a

    def installed_operations(connector)
      @installed_operations ||= {}
      @installed_operations[connector.id] ||= connector.api_operations.where(template_install_id: @install.id).order(:id).to_a
    end

    def installed_modules = @installed_modules ||= ModuleDefinition.for_project(@project).where(template_install_id: @install.id).order(:id).to_a

    def free_item_name(name)
      @taken_items ||= ConfigItem.visible_for_project(@project).pluck(:name).to_set
      chosen = ([ name ] + (2..99).map { |n| "#{name}_#{n}" }).find { |candidate| @taken_items.exclude?(candidate) }
      chosen ||= "#{name}_#{Digest::SHA256.hexdigest("#{@install.id}:#{name}")[0, 6].upcase}"
      @taken_items << chosen
      chosen
    end

    private

    def preconditions_hold?
      @blockers << "this install was removed" if @install.uninstalled_at
      @blockers << "this install was already upgraded" if TemplateInstall.exists?(upgraded_from_id: @install.id)
      @blockers << "this install has no recorded package version; reinstall it" unless @install.package_version
      return false if @blockers.any?

      unless self.class.candidates(@install).exists?(id: @to.id) && @to.version > @install.version
        @blockers << "#{@to.ref} is not a newer version of #{@install.identifier}"
      end
      if @to.revoked?
        @blockers << "version #{@to.version} was #{@to.revocation_kind} by its publisher: #{Authoring::ToolText.line(@to.revocation_reason, max: 200)}"
      end
      unless Feature.enabled?(:workflow_action_steps, company: @company)
        @blockers << "REST connectors and blocks are not enabled for this company"
      end
      @blockers.empty?
    end

    # The target's bytes, proven by the resolver (digest, identity, validity, every dependency at its exact version and
    # digest, already installed here).
    def verified_target
      result = Resolver.new(root: @to, company: @company, project: @project, lock: @lock).call
      @blockers.concat(result.errors)
      result.order.reject { |version| version.id == @to.id }.each do |version|
        @blockers << "it needs #{version.ref}, which is not installed in this project; install it first"
      end
      return if @blockers.any?

      @reused = result.reused
      package = @to.to_package
      brought = Templates::Package::RESOURCE_SECTIONS - Resolver::DEPENDENCY_SECTIONS
      extra = brought.select { |section| package.definition[section].present? }
      @blockers << "version #{@to.version} brings #{extra.join(', ').tr('_', ' ')}, which an upgrade does not install" if extra.any?
      package if @blockers.empty?
    end

    def verified_source
      package = @install.package_version.to_package
      return package if package.digest == @install.package_digest && @install.package_version.package_digest == @install.package_digest

      @blockers << "the installed version does not match its recorded digest"
      nil
    end

    def plan_installed_rows(plan)
      review_state_blockers
      PlanBuilder.new(self, plan, @old_package, @blockers, @callouts).call
    end

    def review_state_blockers
      rows = installed_connectors + installed_connectors.flat_map { |connector| installed_operations(connector) } + installed_modules
      waiting = rows.count { |row| !row.reviewed? && !row.rejected? }
      if waiting.positive?
        @blockers << "#{waiting} #{waiting == 1 ? 'row' : 'rows'} of version #{@install.version} still #{waiting == 1 ? 'waits' : 'wait'} " \
                     "for review; approve or reject #{waiting == 1 ? 'it' : 'them'} first"
      end
      @blockers << "version #{@install.version} was revoked by its publisher; uninstall it instead" if rows.any?(&:package_revoked?)
      rejected = rows.select { |row| row.is_a?(ApiOperation) && row.rejected? }
      rejected.each { |row| @blockers << "operation #{Authoring::ToolText.line(row.name, max: 120)} was rejected in this project; uninstall the package instead" }
    end

    def digest(plan)
      rows = installed_connectors + installed_connectors.flat_map { |connector| installed_operations(connector) } + installed_modules
      Digest::SHA256.hexdigest(JSON.generate(canonical(
        "install" => @install.id, "from" => [ @install.version, @install.package_digest ], "to" => [ @to.ref, @to.package_digest ],
        "reused" => plan.reused.map { |ref, install| [ ref, install.id, install.package_digest ] }.sort,
        "rows" => rows.map { |row| [ row.class.name, row.id, Authoring::Review.digest_for(row) ] },
        "connectors" => plan.connectors, "secrets" => plan.secrets, "modules" => plan.modules,
        "steps" => plan.affected_steps, "callouts" => plan.callouts, "blockers" => plan.blockers
      )))
    end

    def canonical(value)
      case value
      when Hash then value.sort_by { |key, _| key.to_s }.to_h { |key, inner| [ key.to_s, canonical(inner) ] }
      when Array then value.map { |inner| canonical(inner) }
      when Symbol then value.to_s
      else value
      end
    end
  end
end
