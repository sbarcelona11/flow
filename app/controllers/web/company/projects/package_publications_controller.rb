# frozen_string_literal: true

# Publishes part of a project to the company's private catalog (C9). Web only, behind a live session of a project writer.
class Web::Company::Projects::PackagePublicationsController < Web::Company::Projects::ApplicationController
  requires_feature :workflow_action_steps
  rate_limit to: 10, within: 1.minute, only: :create, by: -> { current_user.id },
             with: -> { render json: { error: "Too many publishes. Try again in a minute." }, status: :too_many_requests }

  LIST_LIMIT = 500

  rescue_from Packages::Publisher::Refused do |error|
    render json: { error: error.errors.first, errors: error.errors }, status: :unprocessable_content
  end
  rescue_from ActiveRecord::RecordNotUnique do
    render json: { error: "That version is already published.", errors: [ "That version is already published." ] }, status: :unprocessable_content
  end
  rescue_from ActiveRecord::RecordInvalid do |error|
    message = error.record.errors.full_messages.to_sentence
    render json: { error: message, errors: [ message ] }, status: :unprocessable_content
  end
  rescue_from Authoring::Review::ImpersonationRefused do |error|
    render json: { error: error.message }, status: :forbidden
  end

  # What the publish dialog offers: only what a package can carry, which is what is reviewed, enabled and made here.
  def new
    render json: {
      namespace: current_project.company.slug,
      connectors: connectors.map { |connector| connector_props(connector) },
      blocks: blocks.map { |block| { id: block.id, label: block.manifest["label"].presence || block.slug, ref: block_ref(block) } },
      workflows: workflows.map { |workflow| { id: workflow.id, name: workflow.name } },
      reviewer_steps: reviewer_steps(workflows),
      published: published_props
    }
  end

  def create
    row = Packages::Publisher.publish!(
      project: current_project, user_session: current_user_session, slug: params[:slug], name: params[:name], summary: params[:summary],
      version: params[:version], api_connector_ids: ids(:api_connector_ids), module_definition_ids: ids(:module_definition_ids),
      workflow_ids: ids(:workflow_ids), reviewer_labels: params[:reviewer_labels]
    )
    render json: { ref: row.ref, version: row.version, name: row.name, path: company_company_package_path(row.slug) }, status: :created
  end

  private

  def ids(key) = Array(params[key]).first(LIST_LIMIT).filter_map { |value| Integer(value.to_s, 10, exception: false) }

  def workflows = @workflows ||= current_project.workflows.active.order(:name).limit(LIST_LIMIT).to_a

  # The approvals whose reviewers the package will ask for again, so the dialog can ask for the role to call them.
  def reviewer_steps(listed)
    Step.not_deleted.where(workflow_id: listed.map(&:id), kind: "approval").order(:workflow_id, :position, :id).select do |step|
      step.kind_config.to_h["reviewers"].present?
    end.map { |step| { workflow_id: step.workflow_id, step_id: step.id, step_name: step.name } }
  end

  def connectors
    reviewed(ApiConnector.for_project(current_project)).includes(:api_operations).order(:name).limit(LIST_LIMIT)
  end

  def blocks
    reviewed(ModuleDefinition.for_project(current_project).where(kind: "block")).order(:namespace, :slug, :version).limit(LIST_LIMIT)
  end

  # Rows that came from another package are required by it, not re-exported, so they are not offered.
  def reviewed(scope)
    scope.where(enabled: true, package_revoked_at: nil, template_install_id: nil).where.not(reviewed_at: nil)
  end

  def connector_props(connector)
    { id: connector.id, name: connector.name, host: connector.host, operations: connector.api_operations.count(&:enabled) }
  end

  def block_ref(block) = "#{block.namespace}/#{block.slug}@#{block.version}"

  def published_props
    PackageVersion.for_company(current_company).group(:slug).maximum(:version).sort.map do |slug, version|
      { slug: slug, latestVersion: version }
    end
  end
end
