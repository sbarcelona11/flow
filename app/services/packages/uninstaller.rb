# frozen_string_literal: true

module Packages
  # Removes a package install from its project (C16): archives the connectors it created (their operations become
  # unreachable), its module definitions and its MCP servers, and marks the install, together with the installs it
  # replaced by upgrading.
  # Refused, with the list, while a saved step or a running one still uses any of it, while a block outside it calls
  # one of its connectors, or while another install depends on it. Config items, agents, workflows and other copies stay;
  # no history is deleted.
  class Uninstaller
    Result = Data.define(:ok, :blockers)

    BLOCKER_LIMIT = 50
    CHAIN_LIMIT = 50

    def initialize(install:, user:)
      @install = install
      @project = install.project
      @user = user
    end

    def blockers
      return [ blocker("this install was already removed") ] if @install.uninstalled_at

      (dependent_blockers + step_blockers + running_blockers + block_blockers).first(BLOCKER_LIMIT)
    end

    def call
      TemplateInstall.transaction do
        @install.lock!
        found = blockers
        next Result.new(ok: false, blockers: found) if found.any?

        archived = archive!
        installs.each { |install| install.update!(uninstalled_at: Time.current, uninstalled_by: @user) }
        audit!(archived)
        Result.new(ok: true, blockers: [])
      end
    end

    private

    # The install and the versions it replaced: an upgrade moves rows forward and leaves the older ones behind.
    def installs
      @installs ||= begin
        chain = [ @install ]
        while chain.size < CHAIN_LIMIT && (previous = chain.last.upgraded_from) && previous.project_id == @project.id
          chain << previous
        end
        chain.select { |install| install.uninstalled_at.nil? }
      end
    end

    def install_ids = installs.map(&:id)

    def connectors = @connectors ||= ApiConnector.for_project(@project).where(template_install_id: install_ids).to_a

    def definitions = @definitions ||= ModuleDefinition.for_project(@project).where(template_install_id: install_ids).to_a

    def operations
      @operations ||= ApiOperation.where(api_connector_id: connectors.map(&:id))
                                  .or(ApiOperation.where(template_install_id: install_ids)).index_by(&:id)
    end

    def refs = @refs ||= definitions.to_h { |definition| [ "#{definition.namespace}/#{definition.slug}@#{definition.version}", definition ] }

    def dependent_blockers
      ref = @install.package_version&.ref
      return [] unless ref

      TemplateInstall.where(project_id: @project.id, uninstalled_at: nil).where.not(id: install_ids)
                     .joins(:package_version)
                     .where("package_versions.definition -> 'requires' -> 'packages' @> ?::jsonb", [ { "ref" => ref } ].to_json)
                     .includes(:package_version).limit(BLOCKER_LIMIT)
                     .map { |install| blocker("#{install.package_version.ref} depends on it") }
    end

    def using(scope)
      scope.where("(steps.kind_config ->> 'target' = 'rest_operation' AND steps.kind_config ->> 'api_operation_id' IN (?)) " \
                  "OR steps.kind_config ->> 'block' IN (?) OR steps.composite ->> 'ref' IN (?)",
                  operations.keys.map(&:to_s).presence || [ "" ], refs.keys.presence || [ "" ], refs.keys.presence || [ "" ])
    end

    def project_steps
      Step.joins(:workflow).where(workflows: { scope_type: "Project", scope_id: @project.id })
    end

    def step_blockers
      using(project_steps.not_deleted.where(workflows: { deleted_at: nil })).includes(:workflow).order(:workflow_id, :position)
        .limit(BLOCKER_LIMIT).map { |step| blocker(what_uses(step), step: step) }
    end

    # A run in progress keeps the step rows it started from, even ones removed from the workflow since.
    def running_blockers
      running = StepRun.unfinished.joins(:workflow_run).merge(WorkflowRun.active).where(workflow_runs: { project_id: @project.id })
      using(project_steps.where(id: running.select(:step_id))).includes(:workflow).limit(BLOCKER_LIMIT)
        .map { |step| blocker("is running now; wait for the run to end", step: step) }
    end

    def block_blockers
      return [] if connectors.empty?

      ModuleDefinition.for_project(@project).where.not(template_install_id: install_ids).or(
        ModuleDefinition.for_project(@project).where(template_install_id: nil)
      ).where(bound_connection_type: "ApiConnector", bound_connection_id: connectors.map(&:id)).limit(BLOCKER_LIMIT).map do |definition|
        connector = connectors.find { |row| row.id == definition.bound_connection_id }
        blocker("block #{definition.namespace}/#{definition.slug}@#{definition.version} calls #{line(connector.name)}")
      end
    end

    def what_uses(step)
      config = step.kind_config.to_h.stringify_keys
      ref = [ config["block"], step.composite.to_h.stringify_keys["ref"] ].find { |candidate| refs.key?(candidate) }
      return "uses block #{line(ref)}" if ref

      operation = operations[config["api_operation_id"].to_i]
      connector = connectors.find { |row| row.id == operation.api_connector_id } || operation.api_connector
      "calls #{line(connector.name)} · #{operation.http_method} #{line(operation.path)}"
    end

    def blocker(what, step: nil)
      { workflow: step && { id: step.workflow.id, name: line(step.workflow.name) }, step: step && { id: step.id, name: line(step.name) },
        what: what }
    end

    def line(text) = Authoring::ToolText.line(text.to_s, max: 120)

    def archive!
      now = Time.current
      { "ApiConnector" => ApiConnector.where(id: connectors.map(&:id)).update_all(archived_at: now, enabled: false, updated_at: now),
        "ModuleDefinition" => ModuleDefinition.where(id: definitions.map(&:id)).update_all(archived_at: now, enabled: false, updated_at: now),
        "MCPServer" => MCPServer.for_project(@project).where(template_install_id: install_ids, archived_at: nil)
                                .update_all(archived_at: now, enabled: false, updated_at: now) }
    end

    def audit!(archived)
      version = @install.package_version
      Audit.create!(
        auditable: @install, associated: @project, user: @user, username: @user.email, action: "package.uninstalled",
        audited_changes: { "ref" => version&.ref || "#{@install.identifier}@#{@install.version}", "digest" => @install.package_digest,
                           "installs" => install_ids, "archived" => archived },
        comment: "#{@user.email}: uninstalled #{@install.identifier}@#{@install.version}"
      )
    end
  end
end
