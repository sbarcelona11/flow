# frozen_string_literal: true

# The props of the project's workflow list page, shared by the Workflows list and
# the Automations entry, which renders the same page.
module WorkflowListProps
  extend ActiveSupport::Concern
  include RunnerOptions

  WORKFLOW_TEMPLATE_LIMIT = 50
  # Both sources are cut at the limit by this order and merged by the same key (case-insensitive name), so the merged list is the first 50 by name when the database collation orders names like Ruby's byte order (a locale collation can order punctuation differently; it matters only past 50 templates).
  TEMPLATE_NAME_ORDER = Arel.sql("LOWER(name)")

  private

  def workflow_list_props
    # `steps: :sub_steps` because StepResource serializes the sub-steps of every step;
    # `visible_steps` filters in Ruby so the preload survives (see Workflow#visible_steps).
    # Run counts come from attach_run_stats: includes(:runs) would load every historical run.
    workflows = Workflow.attach_run_stats(
      Workflow.visible_for_project(current_project).includes(:base_resource_links, steps: %i[sub_steps resource_links])
    )
    archived = Workflow.for_project(current_project).not_drafts.where.not(deleted_at: nil).order(deleted_at: :desc)

    {
      project: project_props,
      workflows: workflows.map { |w|
        WorkflowResource.new(w).to_h.merge(
          steps: w.visible_steps.map { |s| StepResource.new(s).to_h }
        )
      },
      archived_workflows: archived.map { |w| { id: w.id, name: w.name, archived_at: w.deleted_at } },
      configured_agents: current_project_membership&.configured_agents || [],
      default_agent_runtime: current_project_membership&.default_agent_runtime,
      # Company-scoped assets are shared with every project in the company and are
      # already offered by the assets page, the session form and the Aixle Builder.
      # `current_project.assets` walks the has_many and sees project-owned rows only,
      # so the workflow builder was the one picker that could not reach them.
      assets: InertiaRails.defer(group: "resources") {
        Asset.accessible_from_project(current_project).map { |r| AssetPickerResource.new(r).to_h }
      },
      repositories: InertiaRails.defer(group: "resources") {
        Repository.visible_for_project(current_project).map { |r| PickerResource.new(r).to_h }
      },
      # Names and types only — a config item's value never reaches a prop.
      config_items: InertiaRails.defer(group: "resources") {
        ConfigItem.visible_for_project(current_project).map { |r| ConfigItemPickerResource.new(r).to_h }
      },
      aws_oidc_roles: InertiaRails.defer(group: "resources") { aws_oidc_role_options },
      integrations: InertiaRails.defer(group: "resources") { integration_options },
      agent_models: InertiaRails.defer(group: "resources") {
        current_project_membership&.agent_models_for_props || []
      },
      runners: InertiaRails.defer(group: "resources") { runner_options },
      workflow_templates: -> { workflow_template_options }
    }
  end

  def workflow_template_options
    return [] unless Web::Company::TemplateInstallsPolicy.new(policy_context, nil).install_into_project?

    catalog = CatalogTemplate.listed.where(kind: "workflow").order(TEMPLATE_NAME_ORDER).limit(WORKFLOW_TEMPLATE_LIMIT).map do |template|
      workflow_template_option(template, "catalog", template.version,
                               new_company_template_install_path(namespace: template.namespace, slug: template.slug, project_id: current_project.id))
    end
    own = PackageVersion.newest_installable(current_company.id).where(kind: "workflow").order(TEMPLATE_NAME_ORDER).limit(WORKFLOW_TEMPLATE_LIMIT).map do |version|
      workflow_template_option(version, "company", version.version,
                               new_company_template_install_path(namespace: version.namespace, slug: version.slug, project_id: current_project.id,
                                                                 source: "company", version: version.version))
    end
    (catalog + own).sort_by { |option| option[:name].downcase }.first(WORKFLOW_TEMPLATE_LIMIT)
  end

  def workflow_template_option(template, source, version, install_path)
    { name: template.name, summary: template.summary, namespace: template.namespace, slug: template.slug,
      source: source, version: version, install_path: install_path }
  end

  def integration_options
    Integration.attachable_for_project(current_project).map { |integration| IntegrationPickerResource.new(integration).to_h }
  end

  def aws_oidc_role_options
    AwsOidcRole.for_project(current_project).order(:name).map { |role| AwsOidcRolePickerResource.new(role).to_h }
  end
end
