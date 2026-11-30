# frozen_string_literal: true

module Packages
  # Publishes part of a project to its company's private catalog (C9): the connectors, blocks and workflows the
  # person picked, exported as a package, recorded as an immutable `package_versions` row that only the company's
  # members can see. It goes through the same exporter and Validator as a public package and nothing weaker, and a
  # version, once published, is never rewritten.
  #
  # Web only: a live, non-impersonated session of a writer of the source project. No tool calls this (a test pins it).
  class Publisher
    class Refused < StandardError
      attr_reader :errors

      def initialize(errors)
        @errors = Array(errors)
        super(@errors.join("; "))
      end
    end

    def self.publish!(**) = new(**).call

    def initialize(project:, user_session:, slug:, name:, version:, summary: nil, api_connector_ids: [], module_definition_ids: [],
                   workflow_ids: [], reviewer_labels: {})
      @project = project
      @user_session = user_session
      @slug = slug.to_s.strip
      @name = name.to_s.strip
      @summary = summary.to_s.strip.presence
      @version = version
      @api_connector_ids = Array(api_connector_ids)
      @module_definition_ids = Array(module_definition_ids)
      @workflow_ids = Array(workflow_ids)
      @reviewer_labels = reviewer_labels
    end

    def call
      user = publishing_user!
      refuse!("Choose at least one connector, block or workflow to publish.") if nothing_chosen?
      refuse!("Give the package a name.") if @name.empty?
      number = version_number!

      company = @project.company
      if CatalogNamespace.exists?(name: company.slug) || PackageVersion.public_catalog.exists?(namespace: company.slug)
        refuse!("#{company.slug} is also a public publisher's namespace, so a package of yours would read as theirs. " \
                "Ask an administrator to change the company's slug before publishing.")
      end
      if CatalogSource.exists?(namespace: company.slug)
        refuse!("#{company.slug} is also a partner source's namespace, so a package of yours would read as theirs. " \
                "Ask an administrator to change the company's slug before publishing.")
      end
      PackageVersion.transaction do
        company.lock!
        newest = PackageVersion.for_company(company).where(slug: @slug).maximum(:version)
        refuse!("Version #{number} is already published. A published version never changes; publish version #{newest + 1} or higher.") if newest && number <= newest

        package = export(company.slug, number)
        row = PackageVersion.create!(
          company: company, namespace: package.namespace, slug: package.slug, version: package.version, kind: package.kind, name: package.name,
          summary: package.definition["summary"], definition: package.definition, files: CatalogTemplate.serialize_files(package),
          package_digest: package.digest, published_by: user, source_project: @project
        )
        installable!(row, company)
        audit!(row, user)
        row
      end
    end

    private

    def publishing_user!
      session = @user_session
      raise ArgumentError, "publishing needs a signed-in web session" unless session.is_a?(UserSession) && session.persisted? && UserSession.live.exists?(session.id)

      raise Authoring::Review::ImpersonationRefused, "publishing to the company catalog needs the person's own session, not an impersonated one" if session.impersonator_id.present?

      user = session.user
      context = ProjectContext.new(user, {}, project: @project, user_session: session)
      allowed = Web::Company::Projects::PackagePublicationsPolicy.new(context, :package_publications).create?
      raise Refused, "You can't publish this project's packages." unless allowed

      user
    end

    def nothing_chosen? = [ @api_connector_ids, @module_definition_ids, @workflow_ids ].all?(&:empty?)

    def version_number!
      number = Integer(@version.to_s, 10, exception: false)
      refuse!("The version must be a whole number, 1 or higher.") unless number&.positive?

      number
    end

    def export(namespace, number)
      Templates::Exporter.new(
        project: @project, namespace: namespace, slug: @slug, name: @name, summary: @summary, version: number,
        workflow_ids: @workflow_ids, api_connector_ids: @api_connector_ids, module_definition_ids: @module_definition_ids,
        include_board: false, include_assets: false, public_catalog: false, reviewer_labels: @reviewer_labels
      ).call.package
    rescue Templates::Exporter::ExportError => e
      raise Refused, e.errors
    end

    # A package nobody could install is not published: its dependencies must resolve in this company's catalog now.
    def installable!(row, company)
      result = Resolver.new(root: row, company: company, project: nil).call
      raise Refused, result.errors unless result.ok?
    end

    def audit!(row, user)
      Audit.create!(
        auditable: row, associated: @project, user: user, username: user.email, action: "package.published",
        audited_changes: { "ref" => row.ref, "digest" => row.package_digest, "trust" => "company", "kind" => row.kind },
        comment: "#{user.email}: published #{row.ref} to the company catalog"
      )
    end

    def refuse!(message) = raise(Refused, message)
  end
end
