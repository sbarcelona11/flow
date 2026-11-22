# frozen_string_literal: true

module PersonalTools
  # The template catalog, as its public page browses it.
  class SearchTemplateCatalog < Base
    tool do
      display_name "Search Template Catalog"
      description "Search the template catalog: ready-made connectors, boards, workflows and whole projects " \
                  "reviewed by the Flow maintainers. Omit the query to list everything. Read one with " \
                  "get_template, then install_template. Packages published to your own company's private " \
                  "catalog are listed too, with source \"company\" (install those from the web page)."
      audience :user
      tags :templates
      read_only
      param :query, type: :string, description: "Words to match in the name or summary."
      param :kind, type: :string, enum: Templates::Package::KINDS, description: "Only templates of this kind."
      param :namespace, type: :string, description: "Only templates of this publisher (namespace)."
      param :source, type: :string, enum: %w[public company], description: "Only the public catalog or only your company's private one."
    end

    LIMIT = 50

    def execute
      results = params[:source] == "company" ? [] : public_results
      results += company_results unless params[:source] == "public"
      success(results: results)
    end

    private

    def public_results
      scope = CatalogTemplate.listed.order(install_count: :desc, name: :asc)
      scope = scope.where(kind: params[:kind]) if params[:kind].present?
      scope = scope.where(namespace: params[:namespace]) if params[:namespace].present?
      if params[:query].present?
        pattern = "%#{CatalogTemplate.sanitize_sql_like(params[:query].to_s.strip)}%"
        scope = scope.where("name ILIKE :q OR summary ILIKE :q", q: pattern)
      end
      publishers = CatalogNamespace.all.index_by(&:name)
      scope.limit(LIMIT).map { |template| Templates::Presenter.summary(template, publishers: publishers) }
    end

    # Only the companies this token reaches and where the feature is on; never another company's packages.
    def company_results
      company_ids = catalog_company_ids
      return [] if company_ids.empty?

      scope = PackageVersion.newest_installable(company_ids).includes(:company, :published_by).order(:name)
      scope = scope.where(kind: params[:kind]) if params[:kind].present?
      scope = scope.where(namespace: params[:namespace]) if params[:namespace].present?
      if params[:query].present?
        pattern = "%#{PackageVersion.sanitize_sql_like(params[:query].to_s.strip)}%"
        scope = scope.where("package_versions.name ILIKE :q OR package_versions.summary ILIKE :q", q: pattern)
      end
      scope.limit(LIMIT).map { |version| Templates::Presenter.summary(version) }
    end
  end
end
