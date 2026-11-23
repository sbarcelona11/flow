# frozen_string_literal: true

module MCP
  # Installs a catalog connector into a project as an ordinary MCPServer.
  #
  # The manifest is RE-FETCHED from the registry at install time rather than
  # taken from the mirror. The mirror exists to make browsing and search work
  # offline; an install is a durable configuration and must not be built from a
  # copy that may be up to an hour stale. When the registry is unreachable the
  # mirrored manifest is used instead — a possibly-stale install beats refusing
  # to work while a preview-status third party is down — and the caller is told
  # which happened.
  #
  # Name collisions are resolved rather than raised on: MCPServer#name is unique
  # per project, and installing the same connector twice (or a connector whose
  # title matches a hand-authored server) is a reasonable thing to do.
  class ConnectorInstaller
    class Error < StandardError; end

    Result = Struct.new(:server, :stale, :needs_auth, :needs_review, keyword_init: true)

    # A tool names a secret by its Config Item, optionally behind the auth scheme a header expects.
    SECRET_REFERENCE = /\A(?:(?:Bearer|Token|Basic) )?config_item:(\w+)\z/

    def self.call(...) = new(...).call

    # Exactly one door: `reviewer:`, the token a web controller mints from the signed-in person's session, creates the
    # server approved by them and probes it; `proposal: {user:, origin:, session:}` (a tool) creates it switched off and
    # waiting for review, and nothing contacts it.
    #
    # @param connector [Connector] mirrored catalog entry
    # @param target_id [String] stable target id from the manifest
    # @param values [Hash] user-supplied input values
    # @param project [Project]
    # @param actor [Versions::Actor] who installs it, for the server's version history
    def initialize(connector:, target_id:, values:, project:, actor: Versions::Actor.system, reviewer: nil, proposal: nil)
      self.class.door!(reviewer, proposal)
      @connector = connector
      @target_id = target_id
      @values = values || {}
      @project = project
      @actor = actor
      @reviewer = reviewer
      @proposal = proposal
    end

    def call
      manifest, stale = resolve_manifest
      refuse_unseen_change!(manifest) if @reviewer && !stale
      server = self.class.create_from_manifest(
        project: @project, manifest: manifest, target_id: @target_id, values: @values,
        fallback_name: @connector.name, pin: ->(target) { PackageVersionResolver.pin(target) }, actor: @actor,
        reviewer: @reviewer, proposal: @proposal
      )
      return Result.new(server: server, stale: stale, needs_auth: nil, needs_review: true) if @proposal

      Result.new(server: server, stale: stale, needs_auth: self.class.finish!(server, actor: @actor, reviewer: @reviewer),
                 needs_review: false)
    end

    # The half of an install that contacts the server, for one a person has approved: record what it declares, so a
    # later change is detectable. Best effort on purpose: an unreachable server (or one needing an OAuth token the user
    # has not granted yet) must not block the install, and a missing baseline stays visibly missing rather than being
    # faked as a clean one.
    #
    # The same probe answers a question the manifest cannot: whether the server needs a user to sign in. A registry
    # manifest declares the INPUTS a server takes, never its auth model, so a hosted connector like Notion arrives
    # looking exactly like a public one. Asking the server settles it — an MCP server that requires authorization
    # answers 401 — which is why auth is detected here rather than guessed from the shape of the manifest. Switching to
    # OAuth changes what was approved, so the person's token stamps the switch again.
    #
    # @return [Boolean] whether the server needs a person to sign in to it
    def self.finish!(server, actor:, reviewer:)
      load_tools!(server, actor: actor, reviewer: reviewer).last
    end

    # finish!, with the probe's outcome as well. A server that already has a baseline (one sent back to review after it
    # was approved) is only compared with it: the reviewer approved the tools it showed, so the probe records drift
    # rather than replacing them.
    #
    # @return [Array(ToolDriftDetector::Outcome, Boolean)]
    def self.load_tools!(server, actor:, reviewer:)
      raise ArgumentError, "reviewer: must be the token a web controller mints" unless Authoring::Review.reviewer?(reviewer)

      outcome = server.tool_baseline? ? ToolDriftDetector.enrich(server) : ToolDriftDetector.capture(server)
      needs_auth = outcome.status == :unauthorized && server.auth_type_none? && !server.transport_stdio?
      if needs_auth
        Versions.save!(server, actor: actor) { reviewer.restamp!(server) { server.update!(auth_type: :oauth) } }
      end
      [ outcome, needs_auth ]
    end

    # The half of an install that needs no network: an MCPServer built from a
    # manifest the caller already holds. Template installs call this directly
    # with the manifest snapshot their package carries, so what gets installed
    # is what was reviewed, not whatever the registry serves today — which is
    # also why `pin` (the live install's release lookup) is not applied to
    # them: a snapshot whose package version is not pinned is refused.
    def self.create_from_manifest(project:, manifest:, target_id:, values:, fallback_name:, pin: nil,
                                  actor: Versions::Actor.system, reviewer: nil, proposal: nil, install: nil)
      door!(reviewer, proposal)
      target = ConnectorManifest.find_target(manifest, target_id)
      raise Error, "That install option is no longer offered by this connector" if target.nil?

      refuse_written_secrets!(target, values || {}, project) if proposal && !proposal.key?(:install)
      target = pin.call(target) if pin
      attributes = ConnectorAttributes.build(manifest: manifest, target: target, values: values || {})
      raise Error, ConnectorAttributes.unpinned_message(target) if ConnectorAttributes.unpinned?(target)

      server = project.mcp_servers.new(attributes.merge(name: unique_name(project, attributes[:name].presence || fallback_name),
                                                        template_install: install))
      Versions.save!(server, actor: actor) do
        Authoring::Review.admit!(server, reviewer: reviewer, proposal: proposal)
      end
      server
    rescue ConnectorAttributes::UnsupportedTargetError => e
      raise Error, "This connector cannot be installed: #{e.message}"
    end

    def self.door!(reviewer, proposal)
      raise ArgumentError, "pass either reviewer: (a web caller) or proposal: (a tool), not both and not neither" if reviewer.nil? == proposal.nil?
      raise ArgumentError, "reviewer: must be the token a web controller mints" if reviewer && !Authoring::Review.reviewer?(reviewer)
    end

    # A tool never writes a secret: an answer the manifest treats as a credential must name a Config Item of the
    # project, and no other answer may carry a credential value or name a Config Item that does not exist.
    def self.refuse_written_secrets!(target, values, project)
      secret_keys = ConnectorAttributes.secret_value_keys(target)
      known = ConfigItem.visible_for_project(project).pluck(:name)
      values.each do |key, value|
        Array(value).map(&:to_s).each do |text|
          next if text.blank?

          label = Authoring::ToolText.line(key, max: 60)
          if secret_keys.include?(key.to_s) && !text.match?(SECRET_REFERENCE)
            raise Error, "#{label} is a secret. Name a Config Item instead (config_item:NAME); you never write a secret."
          end

          problem = Authoring::ToolText.credential_problem(text, label)
          raise Error, "#{problem}. Name a Config Item instead (config_item:NAME); you never write a secret." if problem

          missing = text.scan(MCPServer::CONFIG_ITEM_REFERENCE).flatten - known
          raise Error, "#{label} names Config Item #{Authoring::ToolText.line(missing.first, max: 60)}, which does not exist in this project" if missing.any?
        end
      end
    end
    private_class_method :refuse_written_secrets!

    private

    # @return [Array(Hash, Boolean)] manifest and whether it came from the mirror
    def resolve_manifest
      live = ConnectorRegistryClient.fetch(@connector.name, version: @connector.version.presence || "latest")
      return [ live, false ] if live.present? && live["targets"].present?

      Rails.logger.warn("[ConnectorInstaller] Falling back to mirrored manifest for #{@connector.name}")
      [ @connector.manifest, true ]
    end

    # The person picked this install from the mirrored entry, so the registry's answer now must build the same
    # destination; otherwise their approval and the secrets they typed would go to something they never saw.
    def refuse_unseen_change!(live)
      current = ConnectorManifest.find_target(live, @target_id)
      return if current.nil?

      shown = ConnectorManifest.find_target(@connector.manifest, @target_id)
      return if shown && built_destination(@connector.manifest, shown) == built_destination(live, current)

      raise Error, "The registry now serves a different install for this connector than the catalog showed. " \
                   "Reopen the catalog and try again."
    end

    def built_destination(manifest, target)
      attributes = ConnectorAttributes.build(manifest: manifest, target: target, values: @values)
      [ *attributes.values_at(:transport, :url, :command, :args), *attributes.values_at(:headers, :env).map { |map| map&.keys&.sort },
        target["version"] ]
    rescue ConnectorAttributes::UnsupportedTargetError
      :unsupported
    end

    # "Linear" → "Linear (2)" on the second install into the same project.
    def self.unique_name(project, base)
      taken = project.mcp_servers.where("name = ? OR name LIKE ?", base, "#{MCPServer.sanitize_sql_like(base)} (%)").pluck(:name)
      return base if taken.exclude?(base)

      suffix = 2
      suffix += 1 while taken.include?("#{base} (#{suffix})")
      "#{base} (#{suffix})"
    end
    private_class_method :unique_name
  end
end
