# frozen_string_literal: true

class Web::Company::WorkflowCatalogController < Web::Company::ApplicationController
  def index
    workflows = Workflow.published_in_company(current_company)
                        .includes(:steps, :published_by)
                        .order(published_at: :desc)

    project_options = Project.for_user(current_user).for_company(current_company).order(:name)

    render inertia: "Company/WorkflowCatalog/IndexPage", props: {
      workflows: -> { workflows.map { |w| catalog_workflow_props(w) } },
      # Named distinctly from the shared sidebar `projects` prop so this page
      # does not overwrite the favorites-first workspace switcher list.
      project_options: -> { project_options.map { |p| { id: p.id, name: p.name } } }
    }
  end

  def duplicate
    workflow = Workflow.published_in_company(current_company).find(params[:id])
    project = Project.for_user(current_user).for_company(current_company).find(params[:project_id])

    duplicator = WorkflowDuplicator.new(workflow, target_scope: project, actor: version_actor,
                                    reviewer: Authoring::Review.web_reviewer(user_session: current_user_session))
    copy = duplicator.duplicate!

    flash[:notice] = "Workflow and its resources copied to #{project.name}. Assets, repositories, integrations and secrets are not copied."
    flash[:needs_setup] = duplicator.summary[:needs_setup] if duplicator.summary

    redirect_to builder_company_project_workflow_path(project, copy)
  rescue Authoring::Review::ImpersonationRefused
    redirect_to company_workflow_catalog_index_path, alert: "Copying a workflow needs the person's own session, not an impersonated one."
  rescue ActiveRecord::RecordNotFound
    redirect_to company_workflow_catalog_index_path, alert: "Workflow or project not found"
  rescue ActiveRecord::RecordInvalid => e
    redirect_to company_workflow_catalog_index_path,
                alert: "Could not copy #{workflow.name}: #{e.record.errors.full_messages.to_sentence}"
  end

  private

  def catalog_workflow_props(workflow)
    {
      id: workflow.id,
      name: workflow.name,
      description: workflow.description,
      scope_type: workflow.scope_type,
      steps_count: workflow.steps.select { |s| s.deleted_at.nil? }.size,
      published_at: workflow.published_at&.iso8601,
      published_by_name: workflow.published_by&.name
    }
  end
end
