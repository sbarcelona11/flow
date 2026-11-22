# frozen_string_literal: true

# Upgrading a package install to a newer version (C13): `new` shows the plan with its digest, `create` applies exactly
# that plan as the person whose live session confirmed it, and approves what the new version adds in the same
# transaction. A plan that moved since it was shown answers 409 and changes nothing.
class Web::Company::Projects::TemplateInstallUpgradesController < Web::Company::Projects::ApplicationController
  CONFIRMED_SECRETS_LIMIT = 50
  APPROVAL_REFUSED = Web::Company::TemplateInstallsController::APPROVAL_REFUSED

  rate_limit to: 30, within: 1.minute, only: :create, by: -> { current_user.id }

  def new
    install = current_install
    render_plan(install, upgrader(install).plan)
  end

  def create
    install = current_install
    reviewer = Authoring::Review.web_reviewer(user_session: current_user_session)
    return render_plan(install, upgrader(install).plan, status: :conflict, error: "Review the upgrade, then apply it.") if params[:digest].blank?

    result = upgrader(install).apply!(reviewer: reviewer, confirmed_digest: params[:digest].to_s, acknowledged: acknowledged?,
                                      confirmed_secrets: confirmed_secrets) { |applied| approve_created!(applied) }
    redirect_to company_project_template_install_path(current_project, result.install),
                notice: "Upgraded to version #{result.install.version}#{dropped_notice(result)}."
  rescue Packages::Upgrader::PlanChanged => e
    render_plan(install, upgrader(install).plan, status: :conflict, error: e.message)
  rescue Packages::Upgrader::Error, *APPROVAL_REFUSED => e
    render_plan(install, upgrader(install).plan, status: :unprocessable_content, error: "Nothing was changed: #{e.message}")
  rescue ActiveRecord::RecordInvalid => e
    render_plan(install, upgrader(install).plan, status: :unprocessable_content,
                                                 error: "Nothing was changed: #{e.record.errors.full_messages.to_sentence}")
  end

  private

  def current_install = current_project.template_installs.find(params[:template_install_id])

  # Only a version of this very package and source is reachable; anything else is not found.
  def target(install) = @target ||= Packages::Upgrader.candidates(install).find_by!(version: params.require(:version).to_i)

  def upgrader(install) = Packages::Upgrader.new(install: install, to: target(install), user: current_user)

  def acknowledged? = ActiveModel::Type::Boolean.new.cast(params[:acknowledged]) == true

  def confirmed_secrets = Array(params[:confirmed_secrets]).grep(String).first(CONFIRMED_SECRETS_LIMIT)

  # Only rows the new version added, as they were created in this transaction; changed rows were re-stamped already.
  def approve_created!(result)
    records = result.created_records
    return if records.empty?

    Authoring::Review.approve!(records, user_session: current_user_session, project: current_project,
                                        expected_digests: records.to_h { |record| [ record, Authoring::Review.digest_for(record) ] })
  end

  def dropped_notice(result)
    return "" if result.dropped_secrets.empty?

    ". Secrets you did not confirm for the new host were left out; add new values from the checklist"
  end

  def render_plan(install, plan, status: :ok, error: nil)
    render inertia: "Projects/TemplateInstalls/UpgradePage", status: status, props: {
      install: { id: install.id, name: install.package_version&.name || install.slug, ref: install.package_version&.ref,
                 version: install.version },
      plan: present(plan),
      error: error,
      paths: { install: company_project_template_install_path(current_project, install),
               apply: company_project_template_install_upgrade_path(current_project, install) }
    }
  end

  # Plain values only; everything that came from a package is text the page renders as text.
  def present(plan)
    { from: plan.from&.ref, to: plan.to.ref, version: plan.to.version, digest: plan.digest, blockers: plan.blockers,
      callouts: plan.callouts, affected_steps: plan.affected_steps,
      connectors: plan.connectors.map do |row|
        row.slice(:key, :name, :action, :host_from, :host_to, :changes)
           .merge(operations: row[:operations].map { |operation| operation.slice(:name, :action, :label, :effect_from, :effect_to, :changes) })
      end,
      secrets: plan.secrets.map { |secret| secret.slice(:id, :connector, :name, :item, :fallback, :host_from, :host_to, :status) },
      modules: plan.modules.map { |row| row.slice(:ref, :kind, :label, :action, :previous, :diff) } }
  end
end
