# frozen_string_literal: true

# The public template catalog (design D16): readable without signing in.
# Installing goes through Web::Company::TemplateInstallsController, which asks
# a guest to sign in first and brings them back to the version they saw.
class Web::TemplatesController < Web::ApplicationController
  layout "inertia"

  skip_before_action :enforce_onboarding
  skip_before_action :redirect_super_admin_to_admin_panel

  def index
    templates = CatalogTemplate.listed.order(install_count: :desc, name: :asc)
    publishers = CatalogNamespace.all.index_by(&:name)
    render inertia: "Templates/IndexPage", props: {
      templates: templates.map { |template| Templates::Presenter.summary(template, publishers: publishers) },
      signed_in: signed_in?,
      company_packages: company_packages,
      tab: params[:tab] == "company" ? "company" : "public"
    }
  end

  def show
    template = CatalogTemplate.find_by!(namespace: params[:namespace], slug: params[:slug])
    render inertia: "Templates/ShowPage", props: {
      template: Templates::Presenter.detail(template),
      install_path: template.revoked? ? nil : new_company_template_install_path(namespace: template.namespace,
                                                                                 slug: template.slug,
                                                                                 version: template.version),
      signed_in: signed_in?
    }
  end

  private

  # The signed-in member's own company catalog: the newest installable version of each package. Nil when there is none
  # to offer (a guest, or a company without the feature), so the page shows no tab at all.
  def company_packages
    return unless signed_in? && current_company && Feature.enabled?(:workflow_action_steps, company: current_company)

    PackageVersion.newest_installable(current_company.id).includes(:company, :published_by).order(:name).limit(200).map { |version| Templates::Presenter.summary(version) }
  end
end
