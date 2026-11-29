# frozen_string_literal: true

module Authoring
  # The one place a connector, operation or module moves between "proposed", "reviewed" and
  # "rejected". Tools propose; only a person in a signed-in web session approves or rejects.
  # Every transition writes an Audit row in the same transaction as the change.
  class Review
    class AlreadyReviewed < StandardError; end
    class Rejected < StandardError; end
    class Archived < StandardError; end
    class ContentChanged < StandardError; end
    class WrongProject < StandardError; end
    class ConnectorNotReviewed < StandardError; end
    class Revoked < StandardError; end
    class ImpersonationRefused < ArgumentError; end

    AUDIT_ACTIONS = { proposed: "authoring.proposed", approved: "authoring.approved", rejected: "authoring.rejected",
                      archived: "authoring.archived", test_call: "rest.test_call",
                      secret_bound: "authoring.secret_bound" }.freeze
    ARGUMENT_DIGEST_PURPOSE = "rest test call arguments"
    TOOL_ORIGINS = (Authored::ORIGINS - [ "web" ]).freeze
    PACKAGE_ORIGIN = "package"
    PROPOSAL_ORIGINS = (TOOL_ORIGINS - [ PACKAGE_ORIGIN ]).freeze
    CONTENT_COLUMNS = {
      "ApiConnector" => %w[scope_type scope_id name base_url auth_type auth_config default_headers description],
      "ApiOperation" => %w[api_connector_id name http_method path summary description effect input_schema cost_cents unit_cost_cents quantity_path async_config pagination_config response_files],
      "ModuleDefinition" => %w[scope_type scope_id kind namespace slug version manifest]
    }.freeze

    class WebReviewer
      attr_reader :user, :user_session

      private_class_method :new

      def initialize(user, user_session)
        @user = user
        @user_session = user_session
        freeze
      end

      # The session is checked again here: a token minted before the person signed out must not stamp afterwards.
      def stamp!(record)
        Review.send(:live_session!, user_session)
        Review.stamp_web!(record, user, user_session: user_session)
      end

      def restamp!(record, &)
        Review.send(:restamp_web!, record, user, user_session: user_session, &)
      end

      def dup = raise(TypeError, "a reviewer can't be copied")
      def clone(**) = raise(TypeError, "a reviewer can't be copied")
    end

    class << self
      # What a reviewer saw: the content columns only, so the review state, enabled flag and
      # timestamps never change it. approve! takes it back as expected_digests.
      def digest_for(record)
        return Digest::SHA256.hexdigest(canonical(record.review_content).to_json) if record.respond_to?(:review_content)

        columns = CONTENT_COLUMNS.fetch(record.class.name)
        Digest::SHA256.hexdigest(canonical(record.attributes.slice(*columns)).to_json)
      end

      # Keyed, so an enumerable value (an id, an email, a date) cannot be recovered from the audit row by trying guesses.
      def arguments_digest(value)
        key = Rails.application.key_generator.generate_key(ARGUMENT_DIGEST_PURPOSE, 32)
        OpenSSL::HMAC.hexdigest("SHA256", key, canonical(value).to_json)
      end

      # One row per try of a read operation, whatever came of it. The arguments are kept as a keyed digest only, and the
      # answer not at all. The host and the Config Item NAMES say where a secret went.
      def record_test_call!(operation, user:, arguments:, status:, outcome:, host:, config_item_names: [], user_session: nil, origin: nil, origin_session_id: nil)
        person!(user)
        Audit.create!(
          auditable: operation, associated: project_of(operation), user: user, username: user.email,
          action: AUDIT_ACTIONS.fetch(:test_call), remote_address: user_session&.ip_address,
          audited_changes: { "type" => operation.class.name, "arguments_digest" => arguments_digest(arguments), "status" => status,
                             "outcome" => outcome, "host" => host, "config_item_names" => Array(config_item_names).sort }
                             .merge({ "origin" => origin, "origin_session_id" => origin_session_id }.compact),
          comment: "#{user.email}: tried read operation #{operation.id}"
        )
      end

      # The person confirmed which host each named Config Item goes to. Names and hosts only.
      def record_secret_confirmation!(record, user:, bindings:, user_session: nil)
        person!(user)
        Audit.create!(
          auditable: record, associated: project_of(record), user: user, username: user.email,
          action: AUDIT_ACTIONS.fetch(:secret_bound), remote_address: user_session&.ip_address,
          audited_changes: { "type" => record.class.name, "bindings" => bindings },
          comment: "#{user.email}: confirmed #{bindings.join(', ')}"
        )
      end

      # What the web controller hands to a service to create records as reviewed by the person at the keyboard. Only the
      # signed-in person's live cookie session mints it, so a tool, which holds a User and no UserSession, cannot.
      def reviewer_for?(reviewer, user)
        reviewer.is_a?(WebReviewer) && reviewer.user == user
      end

      def reviewer?(reviewer) = reviewer.is_a?(WebReviewer)

      def web_reviewer(user_session:)
        WebReviewer.send(:new, web_person!(user_session), user_session)
      end

      # Needs the person's own live session: an impersonated one (an operator acting as the user) is refused, so operators
      # act through the user's own session or not at all.
      def stamp_web!(record, user, user_session:)
        person!(user)
        live_session!(user_session)
        raise ArgumentError, "the session belongs to someone else" unless user_session.user_id == user.id

        record.assign_attributes(origin: "web", created_by: user, reviewed_by: user, reviewed_at: Time.current)
        bind_connection(record)
        record
      end

      # The one door shape for services that create a record: `reviewer:` (the token a web controller mints) stamps it
      # approved by that person and saves it; `proposal: {user:, origin:, session:}` (a tool) saves it waiting for review,
      # and `proposal: {user:, install:}` (a template install left for review) saves it waiting, tied to that install.
      def admit!(record, reviewer: nil, proposal: nil)
        raise ArgumentError, "pass either reviewer: (a web caller) or proposal: (a tool), not both and not neither" if reviewer.nil? == proposal.nil?

        if proposal&.key?(:install)
          propose_package!(record, install: proposal[:install], user: proposal[:user])
        elsif proposal
          propose!(record, user: proposal[:user], origin: proposal[:origin], session: proposal[:session])
        else
          raise ArgumentError, "reviewer: must be the token a web controller mints" unless reviewer?(reviewer)

          reviewer.stamp!(record)
          record.save!
        end
        record
      end

      def propose!(record, user:, origin:, session: nil)
        if origin == PACKAGE_ORIGIN
          raise ArgumentError, "a package row is proposed with propose_package!, which ties it to its install"
        end
        raise ArgumentError, "a proposal comes from a tool: #{PROPOSAL_ORIGINS.join(' or ')}" unless PROPOSAL_ORIGINS.include?(origin)

        proposal!(record, user: user, origin: origin, session: session)
      end

      # A connector, operation, module or MCP server an install created from a package. It waits for review like any
      # proposal, and points at the install, so its source and its revocation can always be traced. An MCP server may
      # come from a template mirrored before versions were recorded; its install is still what revokes and removes it.
      def propose_package!(record, install:, user:)
        unless install.is_a?(TemplateInstall) && install.persisted? && (install.package_version_id.present? || record.is_a?(MCPServer))
          raise ArgumentError, "a package row needs the install of a recorded package version"
        end
        raise ArgumentError, "#{record.class.name} does not come from packages" unless record.is_a?(PackageProvenance)

        record.template_install = install
        raise WrongProject, "#{record.class.name} belongs to another project than its install" unless project_of(record) == install.project

        proposal!(record, user: user, origin: PACKAGE_ORIGIN, session: nil, **{ "template_install_id" => install.id,
                                                                               "package_version_id" => install.package_version_id }.compact)
      end

      # A tool changed a row a person had approved: it goes back to waiting, disabled, whoever approved it before. The
      # block assigns the change; nothing is saved outside the transaction that audits it.
      def resubmit!(record, user:, origin:, session: nil)
        raise ArgumentError, "a resubmission comes from a tool: #{PROPOSAL_ORIGINS.join(' or ')}" unless PROPOSAL_ORIGINS.include?(origin)
        raise ArgumentError, "only a saved record can be resubmitted" unless record.persisted?
        raise Archived, "#{describe(record)} is archived" if record.respond_to?(:archived?) && record.archived?
        raise Rejected, "#{describe(record)} was rejected" if record.rejected?

        person!(user)
        transaction do
          yield record if block_given?
          record.assign_attributes(origin: origin, origin_session_id: session&.id, enabled: false, reviewed_by: nil, reviewed_at: nil)
          record.save!
          audit!(record, :proposed, user, nil, "resubmitted" => true)
        end
        record
      end

      # A person changed a reviewed row on the web: they saw what they saved, so the row stays reviewed, by them. The
      # block assigns the change and saves; the stamp is assigned first so the same save keeps the row reviewed.
      def approve!(records, user_session:, project:, expected_digests:)
        user = web_person!(user_session)
        records = Array(records)
        check_project!(records, project)
        transaction do
          records.each do |record|
            lock_and_check!(record, project)
            raise Revoked, "#{describe(record)} was revoked by its publisher" if record.respond_to?(:package_revoked?) && record.package_revoked?

            expected = expected_digests.fetch(record) { raise ArgumentError, "no expected digest for #{describe(record)}" }
            raise ContentChanged, "#{describe(record)} changed after it was shown for review" unless digest_for(record) == expected

            ensure_connector_reviewed!(record)
            bound = bind_connection(record)
            record.update!(reviewed_by: user, reviewed_at: Time.current, enabled: true)
            audit!(record, :approved, user, user_session, bound ? { "bound_connection" => record.connection_binding } : {})
          end
        end
        records
      end

      def reject!(records, user_session:, project:)
        user = web_person!(user_session)
        records = Array(records)
        check_project!(records, project)
        transaction do
          records.each do |record|
            lock_and_check!(record, project)
            attributes = { rejected_by: user, rejected_at: Time.current, enabled: false }
            attributes[:archived_at] = Time.current if record.respond_to?(:archive!)
            record.update!(attributes)
            audit!(record, :rejected, user, user_session)
          end
        end
        records
      end

      def archive!(record, user_session:, project:)
        user = web_person!(user_session)
        check_project!([ record ], project)
        transaction do
          record.lock!
          raise WrongProject, "#{describe(record)} belongs to another project" unless project_of(record) == project
          raise Archived, "#{describe(record)} is already archived" if record.archived?

          record.update!(archived_at: Time.current, enabled: false)
          audit!(record, :archived, user, user_session)
        end
        record
      end

      private

      def proposal!(record, user:, origin:, session:, **audit_extra)
        raise ArgumentError, "a proposal is a new record; propose a new version instead" unless record.new_record?

        person!(user)
        record.assign_attributes(origin: origin, created_by: user, origin_session_id: session&.id, enabled: false,
                                 reviewed_by: nil, reviewed_at: nil, rejected_by: nil, rejected_at: nil)
        transaction do
          record.save!
          audit!(record, :proposed, user, nil, audit_extra)
        end
        record
      end

      # Only WebReviewer#restamp! calls this, so a re-stamp always carries the token a web controller minted.
      def restamp_web!(record, user, user_session:)
        raise ArgumentError, "restamping saves through the block" unless block_given?

        person!(user)
        live_session!(user_session)
        raise ArgumentError, "the session belongs to someone else" unless user_session.user_id == user.id
        raise ArgumentError, "only a saved record can be restamped" unless record.persisted?
        raise Rejected, "#{describe(record)} was rejected" if record.rejected?
        raise ArgumentError, "#{describe(record)} was never reviewed, so an edit can't approve it" unless record.reviewed?

        transaction do
          record.assign_attributes(reviewed_by: user, reviewed_at: Time.current)
          yield record
          audit!(record, :approved, user, user_session, "edited" => true)
        end
        record
      end

      # expected_digests: { record => digest_for(record) as the reviewer saw it }, one per record.
      def transaction(&) = ApplicationRecord.transaction(&)

      def person!(user)
        raise ArgumentError, "a signed-in person is required" unless user.is_a?(User)
      end

      # Only the cookie-backed session of the signed-in web user counts. Builder and MCP callers
      # hold a User, never a live UserSession.
      def web_person!(user_session)
        live_session!(user_session)
        user_session.user.tap { |user| person!(user) }
      end

      def live_session!(user_session)
        if user_session.is_a?(UserSession) && user_session.impersonator_id.present?
          raise ImpersonationRefused, "approving, rejecting and creating reviewed records need the person's own session, not an impersonated one"
        end
        return if user_session.is_a?(UserSession) && user_session.persisted? && UserSession.live.exists?(user_session.id)

        raise ArgumentError, "approving and rejecting need a signed-in web session"
      end

      def check_project!(records, project)
        raise ArgumentError, "a project is required" unless project.is_a?(Project)

        records.each do |record|
          raise WrongProject, "#{describe(record)} belongs to another project" unless project_of(record) == project
        end
      end

      def lock_and_check!(record, project)
        record.lock!
        raise WrongProject, "#{describe(record)} belongs to another project" unless project_of(record) == project
        raise Rejected, "#{describe(record)} was rejected" if record.rejected?
        raise AlreadyReviewed, "#{describe(record)} was already reviewed" if record.reviewed?
        raise Archived, "#{describe(record)} is archived" if record.respond_to?(:archived?) && record.archived?
      end

      def ensure_connector_reviewed!(record)
        return unless record.is_a?(ApiOperation)

        connector = ApiConnector.find(record.api_connector_id)
        return if connector.reviewed? && !connector.archived?

        raise ConnectorNotReviewed, "#{describe(record)} belongs to a connector that is not approved"
      end

      # Not part of the digest: the reviewed manifest stays the same bytes, and the binding is what its name meant when approved.
      # A package block was bound by id at install, to the connector the person saw; a name taken since must not move it.
      def bind_connection(record)
        return unless record.is_a?(ModuleDefinition)
        return if record.template_install_id && record.bound_connection_id

        record.bind_connection
      end

      def describe(record) = "#{record.class.name} #{record.id}"

      def project_of(record)
        owner = record.is_a?(ApiOperation) ? record.api_connector : record
        owner.scope
      end

      def audit!(record, event, user, user_session, extra = {})
        impersonator = user_session&.impersonator
        changes = { "type" => record.class.name, "origin" => record.origin, "session_id" => record.origin_session_id,
                    "status" => record.review_state, "digest" => digest_for(record) }
        changes["impersonator_id"] = impersonator.id if impersonator
        changes.merge!(extra)
        Audit.create!(
          auditable: record, associated: project_of(record), user: user, username: user.email,
          action: AUDIT_ACTIONS.fetch(event), audited_changes: changes, remote_address: user_session&.ip_address,
          comment: "#{impersonator ? "#{impersonator.email} as " : ''}#{user.email}: #{event} " \
                   "#{record.class.name.underscore.humanize.downcase} #{record.id}"
        )
      end

      def canonical(value)
        case value
        when Hash then value.sort_by { |key, _| key.to_s }.to_h { |key, inner| [ key.to_s, canonical(inner) ] }
        when Array then value.map { |inner| canonical(inner) }
        else value
        end
      end
    end
  end
end
