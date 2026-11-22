# frozen_string_literal: true

module PersonalTools
  class GetTemplate < Base
    tool do
      display_name "Get Template"
      description "Read a catalog template in full: what it creates, the inputs it asks for, and what it " \
                  "leaves to set up afterwards (secrets, integrations, repositories). Pass its version and " \
                  "commit_sha to install_template so the install refuses if the template changed meanwhile. " \
                  "A package lists its REST connectors (host, auth type, operations and their effects), its " \
                  "modules, its pinned dependencies and its trust (verified publisher or community). What it " \
                  "installs arrives disabled, waiting for a project writer to approve it in the web UI. " \
                  "A package of your own company's private catalog has source \"company\" and is installed from " \
                  "its `install_url` in the web UI."
      audience :user
      tags :templates
      read_only
      param :template, type: :string, description: "Template identifier, namespace/slug (see search_template_catalog).",
                       required: true
      param :source, type: :string, enum: %w[public company],
                     description: "Where to look. Omitted: the public catalog first, then your company's own."
      param :version, type: :integer, description: "A company package's version. Omitted: the newest installable one."
    end

    def execute
      template = CatalogTemplate.find_by_identifier(params[:template]) unless params[:source] == "company"
      return success(Templates::Presenter.detail(template)) if template

      version = company_version unless params[:source] == "public"
      return error("Template '#{params[:template]}' is not in the catalog") unless version

      success(Templates::Presenter.detail(version).merge(install_url: version.revoked? ? nil : install_url(version)))
    end

    private

    # Inside the companies this token reaches only: another company's package is simply not found.
    def company_version
      namespace, slug = params[:template].to_s.split("/", 2)
      return if slug.blank?

      scope = PackageVersion.where(company_id: catalog_company_ids, namespace: namespace, slug: slug).includes(:company, :published_by)
      return scope.find_by(version: params[:version]) if params[:version].present?

      scope.installable.order(version: :desc).first
    end

    def install_url(version)
      Rails.application.routes.url_helpers.new_company_template_install_url(
        namespace: version.namespace, slug: version.slug, version: version.version, source: "company",
        host: Settings.domain, protocol: Settings.protocol
      )
    end
  end
end
