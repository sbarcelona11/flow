# frozen_string_literal: true

# A template install's checklist (design §7.5): what is left to connect, add or
# activate. Items that were completed elsewhere resolve on every render.
class Web::Company::Projects::TemplateInstallsController < Web::Company::Projects::ApplicationController
  REVIEW_LIMIT = 500
  RECORD_TYPES = { "ApiConnector" => 0, "ApiOperation" => 1, "ModuleDefinition" => 2 }.freeze

  rescue_from Authoring::Review::ContentChanged, Authoring::Review::Revoked, Authoring::Review::AlreadyReviewed,
              Authoring::Review::Rejected, Authoring::Review::Archived, Authoring::Review::ConnectorNotReviewed do |error|
    render_show(current_project.template_installs.find(params[:id]), status: :conflict,
                                                                      error: "#{error.message}. Look at it again before approving.")
  end

  def show
    render_show(current_project.template_installs.find(params[:id]))
  end

  # Approves, in one go, the rows of this install (and the dependencies it brought) that the person was shown, each
  # bound to the digest it had on the page. A row not sent stays waiting; a row of anything else is not found.
  def approve
    install = current_project.template_installs.find(params[:id])
    waiting = waiting_rows(install, approving: true).index_by { |record| [ record.class.name, record.id ] }
    expected = Array(params[:digests]).first(REVIEW_LIMIT).to_h do |entry|
      raise ActiveRecord::RecordNotFound unless entry.is_a?(ActionController::Parameters)

      record = waiting[[ entry[:type].to_s, entry[:id].to_i ]] or raise ActiveRecord::RecordNotFound
      [ record, entry[:digest].to_s ]
    end
    return redirect_to(company_project_template_install_path(current_project, install), alert: "There is nothing to approve.") if expected.empty?

    records = expected.keys.sort_by { |record| [ RECORD_TYPES.fetch(record.class.name), record.id ] }
    Authoring::Review.approve!(records, user_session: current_user_session, project: current_project, expected_digests: expected)
    redirect_to company_project_template_install_path(current_project, install), notice: "Approved and enabled."
  end

  def destroy
    install = current_project.template_installs.find(params[:id])
    result = Packages::Uninstaller.new(install: install, user: current_user).call
    return render_show(install.reload, status: :unprocessable_content, uninstall_blockers: result.blockers) unless result.ok

    redirect_to company_project_template_install_path(current_project, install), notice: "Uninstalled. Its connectors and blocks are archived."
  end

  private

  def render_show(install, status: :ok, error: nil, uninstall_blockers: nil)
    Templates::SetupChecklist.new(install, user: current_user).refresh!
    template = install.catalog_template
    may_connect = may_connect_connectors?

    render inertia: "Projects/TemplateInstalls/ShowPage", status: status, props: {
      install: { id: install.id, slug: install.slug, version: install.version, installed_at: install.created_at,
                 name: template&.name || install.slug, setup: template&.setup_markdown },
      items: install.setup_items.map { |item| setup_item_props(install, item, may_connect) },
      reviewer_options: Approvals::Deciders.options(current_project),
      repositories: current_project.repositories.order(:full_name).map { |r| { id: r.id, full_name: r.full_name } },
      integrations_path: company_project_integrations_path(current_project),
      mcp_servers_path: company_project_mcp_servers_path(current_project),
      waiting_for_review: waiting_for_review(install),
      review: waiting_rows(install).map { |record| review_row(record) },
      review_error: error,
      review_paths: { connectors: company_project_api_connectors_path(current_project),
                      modules: company_project_module_definitions_path(current_project) },
      update: update_available(install),
      revocation: revocation(install),
      uninstall: { uninstalled_at: install.uninstalled_at, can_uninstall: policy(policy_method_params).destroy?,
                   blockers: uninstall_blockers || Packages::Uninstaller.new(install: install, user: current_user).blockers }
    }
  end

  # A connect item carries the button's target only for someone the OAuth controller would let connect it (its
  # may_connect_connector? rule), and comes back to this checklist.
  def setup_item_props(install, item, may_connect)
    row = Templates::Presenter.setup_item(item)
    return row unless item.kind == "connect" && may_connect

    row.merge(detail: row[:detail].merge(
      "connect_path" => oauth_api_connector_connect_path(item.detail["connector_id"], return_to: company_project_template_install_path(current_project, install))
    ))
  end

  def may_connect_connectors?
    Web::Company::Projects::ApiConnectorsPolicy.new(policy_context, :api_connector).update? ||
      Web::Company::Projects::IntegrationsPolicy.new(policy_context, current_project).create?
  end

  def revocation(install)
    version = install.package_version
    return unless version&.revocation_kind

    { kind: version.revocation_kind, reason: Authoring::ToolText.line(version.revocation_reason.to_s, max: Packages::RevocationCheck::REASON_MAX) }
  end

  def update_available(install)
    version = Packages::Upgrader.available(install)
    version && { version: version.version, ref: version.ref,
                 path: new_company_project_template_install_upgrade_path(current_project, install, version: version.version) }
  end

  # What this install and the dependencies it brought still wait for, connectors first: nothing of it can run until a
  # writer approves it. A revoked row can never be approved, so it is not offered.
  # `approving` loads what Authoring::Review reads; the page reads the package each row came from.
  def waiting_rows(install, approving: false)
    ids = [ install.id ] + TemplateInstall.where(required_by_id: install.id, project_id: current_project.id).pluck(:id)
    connectors = ApiConnector.for_project(current_project).where(template_install_id: ids)
    pending = lambda do |scope, owner|
      scope = approving ? scope.includes(owner) : scope.includes(template_install: :package_version)
      scope.awaiting_review.where(package_revoked_at: nil).order(:id).limit(REVIEW_LIMIT).to_a
    end
    pending.(connectors, :scope) +
      pending.(ApiOperation.where(template_install_id: ids, api_connector_id: connectors.select(:id)).includes(:api_connector), { api_connector: :scope }) +
      pending.(ModuleDefinition.for_project(current_project).where(template_install_id: ids), :scope)
  end

  def waiting_for_review(install)
    counts = waiting_rows(install).group_by { |record| record.class.name }.transform_values(&:size)
    { connectors: counts.fetch("ApiConnector", 0), operations: counts.fetch("ApiOperation", 0), modules: counts.fetch("ModuleDefinition", 0) }
  end

  # Plain fields a reviewer reads, all from checked columns; the page renders them as text.
  def review_row(record)
    row = { type: record.class.name, id: record.id, digest: Authoring::Review.digest_for(record),
            package: record.template_install&.package_version&.ref }
    case record
    when ApiConnector
      row.merge(name: record.name, host: record.host, auth_type: record.auth_type,
                secret_bindings: Rest::SecretBindings.for(auth_config: record.auth_config, base_url: record.base_url))
    when ApiOperation
      row.merge(name: record.name, connector: record.api_connector.name, label: "#{record.http_method} #{record.path}",
                effect: record.effect, cost_cents: record.cost_cents,
                unit_cost_cents: record.unit_cost_cents, quantity_path: record.quantity_path)
    else
      row.merge(name: record.manifest["label"].presence || record.slug, ref: "#{record.namespace}/#{record.slug}@#{record.version}",
                kind: record.kind, effect: record.manifest["effect"])
    end
  end
end
