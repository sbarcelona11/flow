# frozen_string_literal: true

module Packages
  # Which action targets a revoked package version left behind (C15): an operation whose connector or own row carries
  # `package_revoked_at` or comes from an install of a revoked version, and a block or composite whose module definition
  # does. The version is read directly, so a run is refused the moment it is revoked, whether or not the sweep has run.
  # Run start, the save-time checks and the action pipeline ask it, so a step on revoked content is refused with the
  # publisher's reason wherever it is met.
  class RevocationCheck
    REASON_MAX = 200
    NO_REASON = "no reason was given"

    # "<step>": … for each step of the workflow that names revoked content, in step order.
    def self.errors(workflow, project:)
      steps = workflow.steps.not_deleted.order(:position).to_a
      check = new(project, steps.map { |step| config_of(step) })
      steps.filter_map do |step|
        reason = check.reason(config_of(step))
        %(#{Authoring::ToolText.line(step.name, max: 120).inspect}: #{reason}) if reason
      end
    end

    def self.config_of(step)
      config = step.kind_config.to_h.stringify_keys
      composite = step.composite.to_h.stringify_keys["ref"]
      composite ? config.merge("composite_ref" => composite.to_s) : config
    end

    # The publisher's reason as one plain, bounded line.
    def self.revoked?(record)
      record.package_revoked? || record.template_install&.package_version&.revocation_kind == "revoked"
    end

    def self.reason_of(record)
      text = record&.template_install&.package_version&.revocation_reason
      text.present? ? Authoring::ToolText.line(text, max: REASON_MAX) : NO_REASON
    end

    # @param configs [Array<Hash>] the kind_configs about to be asked about, so they are looked up in two queries
    def initialize(project, configs = [])
      @project = project
      @operations = {}
      @modules = nil
      prefetch_operations(configs.filter_map { |config| operation_id(config) })
    end

    # "its connector X was revoked by its publisher: …", or nil when nothing the config names was revoked.
    def reason(kind_config)
      config = kind_config.to_h.stringify_keys
      if (operation = revoked_operation(config))
        revoked = self.class.revoked?(operation.api_connector) ? operation.api_connector : operation
        noun = revoked.is_a?(ApiConnector) ? "connector #{line(revoked.name)}" : "operation #{line(operation.name)} on #{line(operation.api_connector.name)}"
        return "its #{noun} was revoked by its publisher: #{self.class.reason_of(revoked)}"
      end

      [ config["block"], config["composite_ref"] ].each do |ref|
        definition = ref.is_a?(String) && revoked_modules[ref]
        return "its block #{line(ref)} was revoked by its publisher: #{self.class.reason_of(definition)}" if definition
      end
      nil
    end

    # What the action pipeline and the save-time target check say for an action on revoked content.
    def refusal(kind_config)
      found = reason(kind_config)
      found && "This action's #{found.delete_prefix('its ')}"
    end

    private

    def line(text) = Authoring::ToolText.line(text.to_s, max: 120)

    def operation_id(config)
      config = config.to_h.stringify_keys
      id = config["api_operation_id"]
      config["target"] == "rest_operation" && id.to_s.match?(/\A\d+\z/) ? id.to_i : nil
    end

    def revoked_operation(config)
      id = operation_id(config)
      return unless id

      prefetch_operations([ id ]) unless @operations.key?(id)
      @operations[id]
    end

    def prefetch_operations(ids)
      ids = ids.uniq - @operations.keys
      return if ids.empty? || @project.nil?

      found = ApiOperation.joins(:api_connector)
                          .where(id: ids, api_connectors: { scope_type: "Project", scope_id: @project.id })
                          .where("api_operations.package_revoked_at IS NOT NULL OR api_connectors.package_revoked_at IS NOT NULL " \
                                 "OR api_operations.template_install_id IN (:revoked) OR api_connectors.template_install_id IN (:revoked)",
                                 revoked: revoked_installs)
                          .includes(template_install: :package_version, api_connector: { template_install: :package_version })
                          .index_by(&:id)
      ids.each { |id| @operations[id] = found[id] }
    end

    def revoked_installs
      TemplateInstall.where(project_id: @project.id).joins(:package_version)
                     .where(package_versions: { revocation_kind: "revoked" }).select(:id)
    end

    def revoked_modules
      @modules ||= if @project.nil?
        {}
      else
        scope = ModuleDefinition.for_project(@project)
        scope.where.not(package_revoked_at: nil).or(scope.where(template_install_id: revoked_installs))
             .includes(template_install: :package_version)
             .index_by { |definition| "#{definition.namespace}/#{definition.slug}@#{definition.version}" }
      end
    end
  end
end
