# frozen_string_literal: true

# The company's private catalog (C9). Every lookup is inside the current company: a package of another company is
# a 404, never a 403, so its existence does not leak.
class Web::Company::CompanyPackagesController < Web::Company::ApplicationController
  requires_feature :workflow_action_steps

  LISTED_VERSIONS = 200
  WITHDRAWN_REASON = "Withdrawn by its publisher."

  def index
    redirect_to templates_path(tab: "company")
  end

  def show
    versions = company_versions.where(slug: params[:slug]).order(version: :desc).limit(LISTED_VERSIONS).includes(:published_by).to_a
    raise ActiveRecord::RecordNotFound if versions.empty?

    shown = versions.find(&:installable_now?) || versions.first
    render inertia: "Company/Packages/ShowPage", props: {
      package: Templates::Presenter.detail(shown),
      install_path: shown.revoked? ? nil : install_path(shown),
      versions: versions.map { |version| version_props(version) }
    }
  end

  def withdraw
    take_out("withdrawn", params[:reason].presence || WITHDRAWN_REASON)
  end

  def revoke
    take_out("revoked", params[:reason].to_s.strip)
  end

  private

  def company_versions = PackageVersion.for_company(current_company)

  def take_out(kind, reason)
    version = company_versions.find_by!(slug: params[:slug], version: params[:version])
    raise Pundit::NotAuthorizedError unless manageable?(version)
    return back_to(version, alert: "Say why you are revoking it. The reason is shown to everyone who installed it.") if reason.blank?

    version.revoke!(kind: kind, reason: reason, by: current_user)
    changed = version.saved_changes?
    audit(version, kind, reason) if changed
    Packages::RevocationSweepJob.perform_later([ version.id ]) if kind == "revoked" && version.revocation_kind == "revoked"
    back_to(version, notice: changed ? taken_out_notice(version, kind) : "#{version.ref} was already #{version.revocation_kind}.")
  end

  def taken_out_notice(version, kind)
    return "#{version.ref} is withdrawn. It can't be installed any more; what is installed keeps working." if kind == "withdrawn"

    "#{version.ref} is revoked. What was installed from it is being disabled."
  end

  def audit(version, kind, reason)
    Audit.create!(
      auditable: version, associated: current_company, user: current_user, username: current_user.email, action: "package.revoked",
      audited_changes: { "ref" => version.ref, "digest" => version.package_digest, "kind" => kind, "reason" => reason },
      comment: "#{current_user.email}: #{kind == 'revoked' ? 'revoked' : 'withdrew'} #{version.ref}"
    )
  end

  def back_to(version, **flash)
    redirect_to company_company_package_path(version.slug), **flash
  end

  def policy_for_versions = Web::Company::CompanyPackagesPolicy.new(policy_context, :company_packages)

  # Withdrawing or revoking reaches every project that installed the version, so like publishing it needs the person's
  # own session: an operator impersonating them is refused.
  def manageable?(version) = current_user_session&.impersonator_id.blank? && policy_for_versions.manage?(version)

  def install_path(version)
    new_company_template_install_path(namespace: version.namespace, slug: version.slug, version: version.version, source: "company")
  end

  def version_props(version)
    manageable = manageable?(version)
    {
      version: version.version, ref: version.ref, digest: version.package_digest, kind: version.kind,
      published_at: version.created_at.iso8601, published_by: version.published_by&.name,
      state: version.revocation_kind || "active", reason: version.revocation_reason, install_count: version.install_count,
      install_path: version.revoked? ? nil : install_path(version),
      can_manage: manageable && version.revocation_kind != "revoked"
    }
  end
end
