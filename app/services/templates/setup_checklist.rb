# frozen_string_literal: true

module Templates
  # The actions behind a template install's post-install checklist (design §7.5).
  #
  # Items the user completes here (a secret, a repository, activating a
  # trigger) are marked done by the action. Items that depend on something done
  # elsewhere — an integration connected, an OAuth sign-in — resolve themselves
  # in #refresh!, which the checklist page calls on every render.
  class SetupChecklist
    Error = Class.new(StandardError)

    def initialize(install, user:)
      @install = install
      @project = install.project
      @user = user
    end

    # What stops a template-installed trigger from being turned on: the labels of its install's open connect items and
    # required reviewers items. One answer for every way to switch a trigger on: the checklist, the workflow page,
    # the API and the MCP tool all save the record, and the record asks here. A trigger no install owns has none.
    def self.blockers_for(record, project_id)
      kind = record.is_a?(ColumnWorkflowBinding) ? "column" : "binding"
      TemplateSetupItem.joins(:template_install)
                       .where(kind: "trigger", template_installs: { project_id: project_id })
                       .where("template_setup_items.detail ->> 'trigger_id' = ? AND template_setup_items.detail ->> 'record' = ?", record.id.to_s, kind)
                       .flat_map { |item| blockers(item.template_install) }.uniq
    end

    def self.blockers(install)
      install.setup_items.where(status: %w[pending failed], kind: %w[connect reviewers]).select do |item|
        (item.kind == "connect" || item.detail["required"]) && state(item, install.project) == :open
      end.map { |item| Presenter.setup_label(item) }
    end

    # :done when the person's work is in, :gone when what it was about no longer exists, else :open.
    def self.state(item, project)
      case item.kind
      when "reviewers"
        step = Step.not_deleted.joins(:workflow).where(workflows: { scope_type: "Project", scope_id: project.id }).find_by(id: item.detail["step_id"])
        return :gone unless step

        step.kind_config["reviewers"].present? ? :done : :open
      when "connect"
        connector = ApiConnector.for_project(project).find_by(id: item.detail["connector_id"])
        return :gone unless connector

        Rest::OauthTokens.needs_connection?(connector) ? :open : :done
      end
    end

    def items = @install.setup_items.reload

    def refresh!
      connected = Tool.active_integration_providers(@project)
      @install.setup_items.where(status: %w[pending failed]).find_each do |item|
        done = case item.kind
        when "integration" then connected.include?(item.detail["provider"])
        when "oauth" then oauth_connected?(item)
        when "review" then MCPServer.where(scope: @project, id: item.detail["server_id"]).where.not(reviewed_at: nil).exists?
        when "secret" then !item.detail["connector"] && adopt_existing_secret(item)
        when "reviewers", "connect" then next resolve_by_state!(item)
        else false
        end
        item.update!(status: "done") if done
      end
      self
    end

    # Creates the secret and attaches it wherever the template referenced it.
    def add_secret!(item, value)
      expect_kind!(item, "secret")
      raise Error, "Enter a value" if value.blank?

      ActiveRecord::Base.transaction do
        config_item = ConfigItem.for_project(@project).find_by(name: item.detail["name"])
        if config_item && item.detail["connector"]
          raise Error, "#{item.detail['name']} already exists in this project; check which host it goes to in Connectors → REST APIs"
        end

        config_item ||= @project.config_items.create!(name: item.detail["name"], item_type: "secret", value: value,
                                                      description: item.detail["description"])
        attach!(item, workflow_key: "base_config_item_ids", step_column: :config_item_ids, id: config_item.id)
        item.update!(status: "done")
      end
    end

    # Attaches one of the project's repositories wherever the template needed one.
    def attach_repository!(item, repository_id)
      expect_kind!(item, "repository")
      repository = @project.repositories.find(repository_id)

      ActiveRecord::Base.transaction do
        attach!(item, workflow_key: "base_repository_ids", step_column: :repository_ids, id: repository.id)
        item.update!(status: "done", detail: item.detail.merge("repository_id" => repository.id))
      end
    end

    def set_reviewers!(item, reviewers)
      expect_kind!(item, "reviewers")
      raise Error, "Choose at least one person or team" if reviewers.blank?

      step = Step.not_deleted.joins(:workflow).where(workflows: { scope_type: "Project", scope_id: @project.id }).find(item.detail["step_id"])
      Versions.save!(step.workflow, actor: Versions::Actor.ui(@user)) do
        step.update!(kind_config: step.kind_config.merge("reviewers" => reviewers))
      end
      item.update!(status: "done")
    rescue ActiveRecord::RecordInvalid => e
      raise Error, e.record.errors.full_messages.to_sentence
    end

    # Switches an installed trigger on, restoring the template's own mode. The
    # off-board kinds still have to pass TriggerBinding's auto-run rule, so a
    # workflow with a manual step is refused here with the model's message.
    def activate_trigger!(item)
      expect_kind!(item, "trigger")
      raise Error, item.detail["missing"] if item.detail["missing"]

      refresh!
      open = self.class.blockers(@install)
      raise Error, "Before turning this on: #{open.join('; ')}." if open.any?

      if item.detail["record"] == "column"
        column_bindings.find(item.detail["trigger_id"]).update!(trigger_mode: item.detail["activate_mode"])
      else
        TriggerBinding.where(project: @project).find(item.detail["trigger_id"])
                      .update!(enabled: true, trigger_mode: item.detail["activate_mode"])
      end
      item.update!(status: "done")
    rescue ActiveRecord::RecordInvalid => e
      raise Error, e.record.errors.full_messages.to_sentence
    end

    def recheck!(item)
      raise Error, "Only a server can be checked again" unless %w[oauth probe].include?(item.kind)

      ProbeServersJob.perform_later(@install.id, [ item.detail["server_id"] ])
    end

    def dismiss!(item)
      if item.kind == "connect" || (item.kind == "reviewers" && item.detail["required"])
        raise Error, "This can't be skipped: the trigger stays off until it is done"
      end

      item.update!(status: "dismissed")
    end

    private

    # A reviewers or connect item settles itself: done when the work is in, dismissed with a reason when its step was
    # deleted or its connector archived, so it cannot hold a trigger off for good.
    def resolve_by_state!(item)
      case self.class.state(item, @project)
      when :done then item.update!(status: "done")
      when :gone then item.update!(status: "dismissed", detail: item.detail.merge("reason" => "No longer in this project"))
      end
    end

    def expect_kind!(item, kind)
      raise Error, "Not a #{kind} item" unless item.kind == kind && item.template_install_id == @install.id
    end

    def attach!(item, workflow_key:, step_column:, id:)
      targets = item.detail["attach_to"].to_h
      @project.workflows.where(id: targets["workflow_ids"]).includes(:base_resource_links).find_each do |workflow|
        workflow.update!(workflow_key => (workflow.public_send(workflow_key) | [ id ]))
      end
      Step.joins(:workflow).where(id: targets["step_ids"], workflows: { scope_type: "Project", scope_id: @project.id })
          .includes(:resource_links).find_each { |step| step.update!(step_column => (step.public_send(step_column) | [ id ])) }
    end

    def column_bindings
      ColumnWorkflowBinding.joins(board_column: :board).where(boards: { project_id: @project.id })
    end

    def oauth_connected?(item)
      MCPServer.where(scope: @project, id: item.detail["server_id"]).joins(:oauth_credentials)
               .merge(OauthCredential.with_status(:active)).exists?
    end

    # A secret with the same name added elsewhere (the project's config page)
    # counts: it is attached where the template needed it. Never for a
    # connector's secret (C10): that one is only ever typed here or bound on the
    # install page, so an existing secret can't reach a package's host unseen.
    def adopt_existing_secret(item)
      config_item = ConfigItem.for_project(@project).find_by(name: item.detail["name"])
      return false unless config_item

      attach!(item, workflow_key: "base_config_item_ids", step_column: :config_item_ids, id: config_item.id)
      true
    end
  end
end
