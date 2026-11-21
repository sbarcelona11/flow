# frozen_string_literal: true

module MCP
  # Moves an installed connector to the version the catalog now carries.
  #
  # Never automatic. Updating changes which code runs — a new package version, a
  # new endpoint, possibly new tools — and doing that silently would undo the
  # point of pinning the version in the first place. The platform offers the
  # update and shows what changes; a person applies it.
  #
  # Two things make an update more than a version-string bump:
  #   * the new version may DECLARE NEW REQUIRED INPUTS the install has no value
  #     for, so the caller has to collect them before it can proceed;
  #   * the chosen install target may be gone entirely (a connector that dropped
  #     its npm package, say), which is a refusal rather than a silent switch to
  #     a different target the user never chose.
  #
  # The registry answers both `preview` and `apply`, and it may answer them differently. `preview` returns a digest of
  # the plan it showed; `apply` rebuilds the plan from the registry's answer at that moment and refuses unless the digest
  # matches, so what is saved under the person's approval is what they were shown. When the plan sends the stored
  # header and env values somewhere new, only the ones the person confirmed go with it.
  class ConnectorUpdater
    class Error < StandardError; end
    class PlanChanged < Error; end

    Preview = Struct.new(:from_version, :to_version, :added_inputs, :removed_inputs, :target_missing, :blocked_reason,
                         :from_destination, :to_destination, :destination_changed, :secrets, :digest,
                         keyword_init: true) do
      def target_missing? = !!target_missing
      def blocked? = target_missing? || blocked_reason.present?
      def destination_changed? = !!destination_changed
      # Inputs the user must supply before this update can be applied: newly
      # required, and not already answered by a stored value.
      def required_inputs = added_inputs.select { |i| i["required"] }
    end

    Applied = Struct.new(:server, :dropped_secrets, keyword_init: true)

    Plan = Struct.new(:manifest, :target, :to_destination, :destination_changed, :secrets, :digest, keyword_init: true)

    PLAN_CHANGED = "The registry now serves something different from what you were shown. " \
                   "Look at the update again before applying it."

    class << self
      # Whether the catalog has a different version than the one installed.
      # A blank version on either side means "cannot tell", which is not an
      # update — offering one on a guess would be worse than staying quiet.
      def available?(server, connector)
        return false if server.connector_version.blank? || connector&.version.blank?

        server.connector_version != connector.version
      end

      # What would change, without changing anything: the destination before and after, the stored values that would
      # follow, and the digest `apply` needs. Stored values appear by field, key and Config Item name, never by value.
      def preview(server:, connector:)
        manifest = latest_manifest(connector)
        found = manifest && ConnectorManifest.find_target(manifest, installed_target_id(server))
        base = {
          from_version: server.connector_version,
          to_version: manifest&.dig("version") || connector.version,
          added_inputs: found ? input_diff(found, installed_target(server)) : [],
          removed_inputs: found ? input_diff(installed_target(server), found) : [],
          target_missing: found.nil?,
          from_destination: destination_view(server.transport, server.url, server.command, server.args),
          secrets: []
        }
        return Preview.new(**base) if found.nil?

        target = PackageVersionResolver.pin(found)
        problem = target_problem(target)
        return Preview.new(**base, blocked_reason: problem) if problem

        plan = plan_for(server, manifest, target)
        Preview.new(**base, to_destination: plan.to_destination, destination_changed: plan.destination_changed,
                        secrets: plan.secrets, digest: plan.digest)
      end

      # Applies the plan `preview` showed, or refuses with PlanChanged when the registry or the server moved since.
      #
      # @param expected_digest [String] Preview#digest, as the person saw it
      # @param confirmed_secrets [Array<String>] "field.key" of each stored value the person agreed to send to a new
      #   destination; when the destination does not change, every stored value is kept
      # @param values [Hash] answers for inputs the new version declares for the first time
      def apply(server:, connector:, expected_digest:, confirmed_secrets: [], values: {},
                actor: Versions::Actor.system, reviewer: nil)
        manifest = latest_manifest(connector)
        raise Error, "Could not fetch the new version from the registry" if manifest.blank?

        found = ConnectorManifest.find_target(manifest, installed_target_id(server))
        raise Error, "This version no longer offers the install option you are using" if found.nil?

        target = PackageVersionResolver.pin(found)
        problem = target_problem(target)
        raise Error, problem if problem

        dropped = []
        # The user's own label survives: they may have renamed the server, and an
        # update is not the place to take that back.
        Versions.save!(server, actor: actor) do
          plan = plan_for(server, manifest, target)
          unless ActiveSupport::SecurityUtils.secure_compare(plan.digest, expected_digest.to_s)
            raise PlanChanged, PLAN_CHANGED
          end

          confirmed = plan.destination_changed ? Array(confirmed_secrets).map(&:to_s) : nil
          dropped = confirmed ? plan.secrets.reject { |row| confirmed.include?(secret_id(row)) } : []
          answers = values.to_h.stringify_keys.slice(*input_diff(target, installed_target(server)).map { |i| i["key"] })
          carried = carried_values(server, confirmed)
          attributes = ConnectorAttributes.build(manifest: manifest, target: target, values: carried.merge(answers))
          if reviewer && server.reviewed?
            reviewer.restamp!(server) do
              server.update!(attributes.except(:name))
              record_confirmation(server, reviewer, plan, confirmed)
            end
          else
            server.update!(attributes.except(:name))
          end
        end

        # The old baseline and any drift recorded against it describe code that
        # no longer runs, so both are dropped unconditionally — keeping a warning
        # about a replaced version would be actively misleading. A fresh baseline
        # is then taken where one can be (never for stdio, which is not probed),
        # and its absence stays visible rather than being inherited.
        server.update!(tool_snapshot: {}, tool_snapshot_at: nil, tool_drift: {})
        ToolDriftDetector.capture(server)
        Applied.new(server: server, dropped_secrets: dropped)
      end

      private

      def latest_manifest(connector)
        ConnectorRegistryClient.fetch(connector.name, version: connector.version.presence || "latest") ||
          connector.manifest.presence
      end

      def target_problem(target)
        return "This connector cannot be installed: #{target['unsupported_reason']}" unless target["supported"]

        ConnectorAttributes.unpinned_message(target) if ConnectorAttributes.unpinned?(target)
      end

      def plan_for(server, manifest, target)
        stored = stored_values(server)
        built = ConnectorAttributes.build(manifest: manifest, target: target, values: flat(stored))
        changed = MCPServer.destination(built[:transport], built[:url], built[:command], built[:args]) !=
                  MCPServer.destination(server.transport, server.url, server.command, server.args)
        shown = ConnectorAttributes.build(manifest: manifest, target: target, values: placeholders(flat(stored)))
        to = destination_view(shown[:transport], shown[:url], shown[:command], shown[:args])
        secrets = secret_rows(stored, consumed_keys(target))
        digest = Digest::SHA256.hexdigest(canonical(
          "approved" => server.review_content.except("tool_effects"), "version" => manifest["version"],
          "description" => manifest["description"], "target" => target, "destination" => to,
          "destination_changed" => changed, "secrets" => secrets
        ).to_json)
        Plan.new(manifest: manifest, target: target, to_destination: to, destination_changed: changed, secrets: secrets,
                 digest: digest)
      end

      def stored_values(server)
        MCPServer::SECRET_FIELDS.to_h { |field| [ field.to_s, server.public_send(field) ] }
      end

      # Header and env values share one key space in ConnectorAttributes; env wins a clash, as it always has.
      def flat(stored) = stored["headers"].merge(stored["env"])

      # nil means every stored value is kept: the destination did not change.
      def carried_values(server, confirmed)
        stored = stored_values(server)
        return flat(stored) if confirmed.nil?

        kept = stored.to_h do |field, map|
          [ field, map.select { |key, _| confirmed.include?(secret_id("field" => field, "key" => key)) } ]
        end
        flat(kept)
      end

      # A launch line or URL shown to the person names a Config Item, never a value someone typed.
      def placeholders(values)
        values.to_h do |key, value|
          [ key, value.to_s.match?(ConnectorInstaller::SECRET_REFERENCE) ? value : "<#{key}>" ]
        end
      end

      def secret_rows(stored, consumed)
        stored.flat_map do |field, map|
          map.sort.filter_map do |key, value|
            next unless consumed.include?(key)

            { "field" => field, "key" => key, "config_items" => value.to_s.scan(MCPServer::CONFIG_ITEM_REFERENCE).flatten.uniq }
          end
        end
      end

      # Every key a value can reach the new target through: a declared input or argument, or a `{name}` in a template.
      def consumed_keys(target)
        declarations = Array(target["inputs"]) + Array(target["runtime_arguments"]) + Array(target["package_arguments"])
        templates = [ target["url"], *declarations.map { |d| d["value_template"] } ]
        (declarations.map { |d| d["key"].to_s } + templates.flat_map { |t| t.to_s.scan(/\{(\w+)\}/).flatten }).uniq
      end

      def secret_id(row) = "#{row['field']}.#{row['key']}"

      def destination_view(transport, url, command, args)
        line = MCPServer.new(transport: transport, command: command, args: args)
        return { "transport" => "stdio", "command_line" => line.command_line } if transport.to_s == "stdio"

        { "transport" => transport.to_s, "origin" => MCPServer.origin_of(url), "url" => url }
      end

      def record_confirmation(server, reviewer, plan, confirmed)
        return if confirmed.blank?

        goes_to = plan.to_destination["command_line"] || plan.to_destination["origin"]
        bindings = plan.secrets.select { |row| confirmed.include?(secret_id(row)) }
                       .map { |row| "#{secret_id(row)} → #{goes_to}" }
        return if bindings.empty?

        Authoring::Review.record_secret_confirmation!(server, user: reviewer.user, bindings: bindings,
                                                              user_session: reviewer.user_session)
      end

      def canonical(value)
        case value
        when Hash then value.sort_by { |key, _| key.to_s }.to_h { |key, inner| [ key.to_s, canonical(inner) ] }
        when Array then value.map { |inner| canonical(inner) }
        else value
        end
      end

      def installed_target(server)
        server.installed_connector_target || {}
      end

      def installed_target_id(server)
        installed_target(server)["id"]
      end

      # Declared inputs present in `a` but not in `b`, compared by key.
      def input_diff(a, b)
        b_keys = Array(b["inputs"]).map { |i| i["key"] }
        Array(a["inputs"]).reject { |i| b_keys.include?(i["key"]) }
      end
    end
  end
end
