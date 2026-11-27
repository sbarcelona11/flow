# frozen_string_literal: true

# Block, type and capability definitions of a project, authored in the web UI. Reviewing (approve, reject) lives here and
# nowhere a token reaches: Authoring::Review needs the live cookie session this tree authenticates.
class Web::Company::Projects::ModuleDefinitionsController < Web::Company::Projects::ApplicationController
  requires_feature :workflow_action_steps
  requires_feature :automations_canvas, only: :from_steps
  rate_limit to: 20, within: 1.minute, only: %i[create new_version from_steps], by: -> { current_user.id },
             with: -> { render json: { error: "Too many new blocks. Try again in a minute." }, status: :too_many_requests }
  rate_limit to: 60, within: 1.minute, only: %i[index show], name: "reads", by: -> { current_user.id },
             with: -> { render json: { error: "Too many requests. Try again in a minute." }, status: :too_many_requests }

  class_attribute :listing_limit, default: 500

  class BadRequest < StandardError; end

  rescue_from Modules::Manifest::Invalid, Modules::BlockBuilder::Invalid, Modules::Composite::Extractor::Invalid, BadRequest do |error|
    render json: { error: error.message }, status: :unprocessable_content
  end
  rescue_from ActiveRecord::RecordInvalid do |error|
    render json: { error: error.record.errors.full_messages.to_sentence }, status: :unprocessable_content
  end
  rescue_from ActiveRecord::RecordNotUnique do
    render json: { error: "That block already exists at this version." }, status: :unprocessable_content
  end
  rescue_from Authoring::Review::ContentChanged do |error|
    render json: { error: "#{error.message}. Reload and look at it again before approving." }, status: :conflict
  end
  rescue_from Authoring::Review::AlreadyReviewed, Authoring::Review::Rejected, Authoring::Review::Archived,
              Authoring::Review::ConnectorNotReviewed, Authoring::Review::Revoked do |error|
    render json: { error: error.message }, status: :unprocessable_content
  end

  def index
    rows = project_definitions.includes(:created_by).order(:namespace, :slug, :version).limit(listing_limit + 1).to_a
    truncated = rows.size > listing_limit
    rows = rows.first(listing_limit)
    registry = Modules::Registry.new(current_project)
    listing = { definitions: rows.map { |definition| present(definition, registry: registry) }, truncated: truncated }
    return render json: listing if request.format.json?

    render inertia: "Projects/Blocks/BlocksPage", props: listing.merge(project: project_props, operations: block_source_operations, can_publish: can_publish_packages?)
  end

  def show
    definition = project_definitions.find(params[:id])
    render json: present(definition, with_manifest: true, calls: Modules::BlockCalls.for(project: current_project, definition: definition))
      .merge(packageSource: Packages::Permissions.source_of(definition), sharing: sharing_of(definition))
  end

  def create
    manifest, warnings = manifest_from_params
    definition = ModuleDefinition.new(scope: current_project, manifest: manifest)
    save_web!(definition)
    render json: present(definition, with_manifest: true).merge(warnings: warnings), status: :created
  end

  # Save as block: a selection of the workflow's saved steps becomes a composite block, reviewed by the person who made it.
  def from_steps
    workflow = current_project.workflows.active.find(params.require(:workflow_id))
    result = Modules::Composite::Extractor.new(
      workflow: workflow, step_ids: Array(params[:step_ids]), label: params[:label], description: params[:description],
      namespace: params[:namespace].presence || Modules::BlockBuilder::DEFAULT_NAMESPACE, slug: params[:slug].presence,
      out_ports: Array(params[:out_ports]).map { |port| port.respond_to?(:permit) ? port.permit(:step_id, :output).to_h : {} }
    ).manifest
    definition = ModuleDefinition.new(scope: current_project, manifest: result.manifest)
    save_web!(definition)
    render json: present(definition, with_manifest: true).merge(warnings: result.warnings, step_keys: result.step_keys), status: :created
  end

  # A new version is reviewed content only when a person made the previous one: a version of anything a tool proposed,
  # or of a definition that is still waiting, stays waiting until Authoring::Review.approve! lets it through.
  def new_version
    previous = find_definition
    manifest, warnings = manifest_from_params(previous: previous)
    definition = ModuleDefinition.new(scope: current_project, manifest: manifest)
    if previous.origin == "web" && previous.reviewed?
      save_web!(definition)
    else
      Authoring::Review.propose!(definition, user: current_user, origin: previous.origin == "web" ? "builder" : previous.origin)
    end
    render json: present(definition, with_manifest: true).merge(warnings: warnings), status: :created
  end

  def approve
    definition = find_definition
    digest = params[:expected_digest].to_s
    return render json: { error: "Send the digest of the version you reviewed." }, status: :unprocessable_content if digest.blank?

    Authoring::Review.approve!(definition, user_session: current_user_session, project: current_project,
                                           expected_digests: { definition => digest })
    render json: present(definition.reload)
  end

  def reject
    definition = find_definition
    Authoring::Review.reject!(definition, user_session: current_user_session, project: current_project)
    render json: present(definition.reload)
  end

  def enable
    definition = find_definition
    definition.enabled = true
    definition.save!
    render json: present(definition)
  end

  def disable
    definition = find_definition
    definition.update!(enabled: false)
    render json: present(definition)
  end

  def archive
    definition = find_definition
    if definition.review_state == "waiting"
      Authoring::Review.reject!(definition, user_session: current_user_session, project: current_project)
    else
      Authoring::Review.archive!(definition, user_session: current_user_session, project: current_project)
    end
    render json: present(definition.reload)
  end

  private

  def sharing_of(definition)
    Packages::BlockSharing.for(definition: definition, user: current_user).deep_transform_keys { |key| key.to_s.camelize(:lower) } if definition.kind == "block"
  end

  def find_definition
    ModuleDefinition.for_project(current_project).find(params[:id])
  end

  def project_definitions
    ModuleDefinition.where(scope_type: "Project", scope_id: current_project.id)
  end

  def save_web!(definition)
    Authoring::Review.stamp_web!(definition, current_user, user_session: current_user_session)
    definition.save!
  end

  def project_operations
    ApiOperation.joins(:api_connector).where(api_connectors: { scope_type: "Project", scope_id: current_project.id, archived_at: nil })
  end

  def manifest_from_params(previous: nil)
    source = params[:from_operation]
    text = params[:manifest]
    raise BadRequest, "Send either from_operation or manifest." if source.present? == text.present?

    result = source.present? ? manifest_from_operation(source, previous) : manifest_from_text(text, previous)
    check_composite_allowed!(result.first)
    result
  end

  # E21: authoring a composite needs the canvas flag as well, however the manifest arrives.
  def check_composite_allowed!(manifest)
    return unless manifest["executor"] == "composite"
    return if Feature.enabled?(:automations_canvas, company: current_project.company)

    raise BadRequest, "Composite blocks need the automations canvas, which is not enabled for this company."
  end

  def manifest_from_operation(source, previous)
    raise BadRequest, "from_operation must be an object." unless source.respond_to?(:permit)
    raise BadRequest, "Only a block can be built from an operation." if previous && previous.kind != "block"

    operation = project_operations.find(source[:api_operation_id])
    result = Modules::BlockBuilder.from_operation(
      project: current_project, operation: operation, label: source[:label], description: source[:description].presence,
      settings: source[:settings].presence && Array(source[:settings]).map(&:to_s), effect: source[:effect].presence,
      namespace: previous&.namespace || source[:namespace].presence || Modules::BlockBuilder::DEFAULT_NAMESPACE, slug: previous&.slug
    )
    [ result.manifest, result.warnings ]
  end

  def manifest_from_text(text, previous)
    raise BadRequest, "The manifest must be text (YAML or JSON)." unless text.is_a?(String)

    parsed = Modules::Manifest.parse(text)
    return [ parsed.to_h.deep_dup, [] ] unless previous

    same = { "kind" => previous.kind, "namespace" => previous.namespace, "slug" => previous.slug }
    different = same.find { |attribute, value| parsed.to_h[attribute] != value }
    raise BadRequest, "A new version keeps the same #{different.first} (#{different.second})." if different

    latest = ModuleDefinition.where(scope_type: "Project", scope_id: current_project.id, kind: previous.kind,
                                    namespace: previous.namespace, slug: previous.slug).maximum(:version).to_i
    [ Modules::Manifest.from_hash(parsed.to_h.deep_dup.merge("version" => latest + 1)).to_h.deep_dup, [] ]
  end

  def present(definition, registry: nil, with_manifest: false, calls: nil)
    ModuleDefinitionResource.new(definition, params: { assessment: assess(definition, registry), with_manifest: with_manifest, calls: calls }).to_h
  end

  # The operations a person can build a block from: reviewed and enabled ones on live connectors.
  def block_source_operations
    project_operations.where(enabled: true).where.not(reviewed_at: nil).where(api_connectors: { enabled: true })
                      .includes(:api_connector).order("api_connectors.name", :name).limit(listing_limit).map do |operation|
      { id: operation.id, name: operation.name, summary: operation.summary, effect: operation.effect,
        httpMethod: operation.http_method, path: operation.path, connectorName: operation.api_connector.name,
        host: operation.api_connector.host,
        secretBindings: Rest::SecretBindings.for(auth_config: operation.api_connector.auth_config, base_url: operation.api_connector.base_url) }
    end
  end

  def assess(definition, registry)
    return [ nil, nil ] if definition.archived?
    return [ "invalid", "was revoked by its publisher: #{Packages::RevocationCheck.reason_of(definition)}" ] if definition.package_revoked?

    registry ||= Modules::Registry.new(current_project)
    registry = registry.with_overlay(definition.parsed_manifest, binding: definition.connection_binding) unless definition.enabled?
    entry = registry.public_send(definition.kind, "#{definition.namespace}/#{definition.slug}@#{definition.version}")
    [ entry.status, entry.reason ]
  rescue Modules::Registry::Unknown, Modules::Manifest::Invalid => e
    [ "invalid", e.message ]
  end
end
