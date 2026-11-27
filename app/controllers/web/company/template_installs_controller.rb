# frozen_string_literal: true

# The install page (design §7.2): choose where the template goes, answer its
# inputs, resolve conflicts, then install. `new` renders the plan; `create`
# re-plans and installs only if the plan is still the one the user confirmed.
#
# A package's connectors, operations, blocks and MCP servers arrive waiting for review. "Install and enable" (`enable_now`)
# approves exactly the rows this install created, in the install's own transaction, as the person whose live session
# confirmed the plan digest; that digest covers the permissions summary, the connector names and every secret binding
# (C10, C11).
class Web::Company::TemplateInstallsController < Web::Company::ApplicationController
  skip_before_action :require_auth
  prepend_before_action :require_auth_remembering_template

  SECRET_BINDINGS_LIMIT = 50
  # The page plans a binding before its value is typed; create re-plans with the value itself, so a value left blank
  # there plans as unbound and no longer matches the digest the person confirmed.
  PLANNED_VALUE = "(entered when installing)"
  APPROVAL_REFUSED = [ Authoring::Review::ContentChanged, Authoring::Review::Revoked, Authoring::Review::AlreadyReviewed,
                       Authoring::Review::Rejected, Authoring::Review::Archived, Authoring::Review::ConnectorNotReviewed,
                       Authoring::Review::WrongProject ].freeze

  IMPERSONATION_REFUSED = "Installing a template needs the person's own session, not an impersonated one."

  rescue_from Authoring::Review::ImpersonationRefused do
    next render(json: { error: IMPERSONATION_REFUSED }, status: :forbidden) if request.format.json?

    redirect_back fallback_location: root_path, alert: IMPERSONATION_REFUSED
  end

  def new
    template = find_template
    installer = build_installer(template, idempotency_key: SecureRandom.uuid, secret_bindings: secret_bindings_param(planning: true))
    return render json: DeepKeyCamelizer.call(json_page_props(template, installer)) if request.format.json?

    render inertia: "Templates/InstallPage", props: page_props(template, installer)
  end

  def create
    template = find_template
    reviewer = Authoring::Review.web_reviewer(user_session: current_user_session)
    enable_now = ActiveModel::Type::Boolean.new.cast(params[:enable_now]) == true
    installer = build_installer(template, idempotency_key: params.require(:idempotency_key),
                                          secrets: params[:secrets], confirmed_digest: params[:digest], reviewer: reviewer,
                                          secret_bindings: secret_bindings_param(planning: false), enable_servers: enable_now)
    if request.format.json? && (reason = json_refusal(template))
      return render_json_refusal(reason)
    end
    if (enable_now || request.format.json?) && params[:digest].blank?
      return render_plan_changed(template, "Review what this package may do, then press Install and enable again.")
    end

    result = enable_now ? installer.apply { |installed| approve_installed!(installed) } : installer.apply
    return render_json_created(result) if request.format.json?

    redirect_to company_project_template_install_path(result.project, result.install),
                notice: result.created ? installed_notice(template, result, enable_now) : nil
  rescue Templates::Installer::PlanChanged => e
    render_plan_changed(template, e.message)
  rescue Templates::Planner::Error => e
    refuse_install(template, e.message)
  rescue ActiveRecord::RecordInvalid => e
    refuse_install(template, "Install failed: #{e.record.errors.full_messages.to_sentence}")
  rescue *APPROVAL_REFUSED => e
    refuse_install(template, "Could not enable what this package installs, so nothing was installed: #{e.message}")
  end

  private

  # Keyed by template data — secret names are UPPER_CASE, resolution refs are
  # "agents.<key>" — so they must reach the installer verbatim, not underscored.
  def preserved_param_paths
    [ [ :secrets ], [ :inputs ], [ :resolutions ], [ :secret_bindings ] ]
  end

  # Runs inside the installer's transaction: a refusal here rolls the whole install back. Only rows this install created
  # are approved, never a reused dependency's or anything an agent step uses.
  def approve_installed!(result)
    records = Array(result.created_records)
    return if records.empty?

    Authoring::Review.approve!(records, user_session: current_user_session, project: result.project,
                                        expected_digests: records.to_h { |record| [ record, Authoring::Review.digest_for(record) ] })
  end

  def installed_notice(template, result, enable_now)
    return "#{template.name} is installed. Finish the setup below." unless Array(result.created_records).any? || Array(result.server_ids).any?
    return "#{template.name} is installed and enabled. Finish the setup below." if enable_now

    "#{template.name} is installed. What it brings waits for your review below."
  end

  # 409 with the plan as it is now, so the person reviews it again; nothing was written.
  def refuse_install(template, message)
    return render_json_refusal(message) if request.format.json?

    redirect_to new_company_template_install_path(retry_params(template)), alert: message
  end

  def render_json_refusal(message) = render(json: { error: message }, status: :unprocessable_content)

  def render_json_created(result)
    pending = Templates::PendingSetup.new(result.install, user: current_user).call
    render json: { installId: result.install.id, setupPath: company_project_template_install_path(result.project, result.install),
                   pendingItems: pending.count,
                   connect: pending.connectors.map { |connector| { name: connector.name, path: edit_company_project_api_connector_path(result.project, connector) } } },
           status: :created
  end

  def json_refusal(template)
    return unless template.is_a?(PackageVersion)
    return "This package version is not approved for installing." unless template.approved?

    Modules::CompanyLibrary::PUBLISHED_HERE if params[:project_id].present? && template.source_project_id == params[:project_id].to_i
  end

  def json_page_props(template, installer)
    reason = json_refusal(template)
    return page_props(template, installer) unless reason

    base_props(template, installer).merge(plan: nil, error: reason)
  end

  def render_plan_changed(template, message)
    installer = build_installer(template, idempotency_key: params[:idempotency_key].presence || SecureRandom.uuid,
                                          secret_bindings: secret_bindings_param(planning: true))
    props = page_props(template, installer)
    if request.format.json?
      return render json: DeepKeyCamelizer.call(props.merge(error: props[:error] || message)), status: :conflict
    end

    render inertia: "Templates/InstallPage", props: props.merge(error: props[:error] || message), status: :conflict
  end

  # {NAME => {"value" => ...} | {"config_item_id" => id}}: what the person chose for each connector secret. A choice
  # with neither key leaves the secret unbound.
  def secret_bindings_param(planning:)
    raw = params[:secret_bindings]
    return {} unless raw.respond_to?(:to_unsafe_h)

    raw.to_unsafe_h.first(SECRET_BINDINGS_LIMIT).to_h do |name, choice|
      choice = choice.respond_to?(:to_unsafe_h) ? choice.to_unsafe_h : choice
      [ name.to_s, secret_binding(choice, planning) ]
    end
  end

  def secret_binding(choice, planning)
    return {} unless choice.is_a?(Hash)
    return { "config_item_id" => choice["config_item_id"].to_s } if choice["config_item_id"].present?
    return {} unless choice.key?("value")

    { "value" => planning ? PLANNED_VALUE : choice["value"].to_s }
  end

  # A guest who pressed Install signs in and comes back to this template at the
  # version they saw; nothing else from the request is kept.
  def require_auth_remembering_template
    return if signed_in?

    if params[:namespace].present? && params[:slug].present? && params[:source].blank?
      remember_pending_template_install(namespace: params[:namespace], slug: params[:slug], version: params[:version])
    end
    redirect_to login_path
  end

  # A company's own package is looked up inside the current company only, by exact version; anything else is a public head.
  def find_template
    if params[:source] == "company"
      return PackageVersion.for_company(current_company).find_by!(namespace: params[:namespace], slug: params[:slug], version: params[:version])
    end

    CatalogTemplate.find_by!(namespace: params[:namespace], slug: params[:slug])
  end

  def build_installer(template, idempotency_key:, secrets: nil, confirmed_digest: nil, reviewer: nil, secret_bindings: {}, enable_servers: false)
    Templates::Installer.new(
      **template_source(template), user: current_user, target: target(template), idempotency_key: idempotency_key,
      inputs: hash_param(:inputs), secrets: hash_param(:secrets, secrets), resolutions: hash_param(:resolutions),
      expected: { version: params[:version].presence }.compact, confirmed_digest: confirmed_digest.presence,
      actor: version_actor, reviewer: reviewer, secret_bindings: secret_bindings, enable_servers: enable_servers
    )
  end

  def template_source(template)
    template.is_a?(PackageVersion) ? { package_version: template } : { catalog_template: template }
  end

  def target(template)
    if params[:project_id].present? && template.kind != "project"
      { project: writable_projects.find(params[:project_id]) }
    else
      { company: current_company, project_name: params[:project_name] }
    end
  end

  def writable_projects
    Project.for_user(current_user).for_company(current_company).with_state(:active).order(:name)
  end

  def hash_param(key, value = params[key])
    return {} unless value.respond_to?(:to_unsafe_h) || value.is_a?(Hash)

    (value.respond_to?(:to_unsafe_h) ? value.to_unsafe_h : value).to_h.transform_values(&:to_s)
  end

  def page_props(template, installer)
    plan = installer.plan(require_inputs: false)
    base_props(template, installer).merge(plan: Templates::Presenter.plan(plan), error: nil)
  rescue Templates::Planner::Error => e
    base_props(template, installer).merge(plan: nil, error: e.message)
  end

  def base_props(template, installer)
    {
      template: Templates::Presenter.detail(template),
      idempotency_key: installer.idempotency_key,
      company_name: current_company.name,
      projects: template.kind == "project" ? [] : writable_projects.map { |p| { id: p.id, name: p.name } },
      config_items: bindable_config_items,
      # Keyed by template data (input keys, "agents.<key>", secret names), so sent as pairs:
      # Inertia camelizes every hash key it ships, which would mangle them.
      selection: { project_id: params[:project_id].presence&.to_i, project_name: params[:project_name],
                   inputs: pairs(hash_param(:inputs)), resolutions: pairs(hash_param(:resolutions)),
                   secret_bindings: pairs(binding_choices) }
    }
  end

  # Names only: the secrets of the chosen project a connector secret can be bound to.
  def bindable_config_items
    project = params[:project_id].present? && writable_projects.find_by(id: params[:project_id])
    return [] unless project

    ConfigItem.visible_for_project(project).where(item_type: "secret").order(:name).limit(500).map { |item| { id: item.id, name: item.name } }
  end

  def binding_choices
    secret_bindings_param(planning: true).transform_values do |binding|
      if binding.key?("config_item_id") then "item:#{binding['config_item_id']}"
      elsif binding.key?("value") then "value"
      else ""
      end
    end
  end

  def pairs(hash) = hash.map { |key, value| { key: key, value: value } }

  def retry_params(template)
    { namespace: template&.namespace || params[:namespace], slug: template&.slug || params[:slug],
      source: params[:source].presence, version: (params[:version].presence if params[:source] == "company"),
      project_id: params[:project_id].presence,
      project_name: params[:project_name].presence, inputs: hash_param(:inputs).presence,
      resolutions: hash_param(:resolutions).presence }.compact
  end
end
