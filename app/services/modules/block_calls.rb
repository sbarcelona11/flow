# frozen_string_literal: true

module Modules
  # What a REST block would call right now, resolved the way the registry resolves it: its connector and operation by name in
  # the block's project. A reviewer reads this next to the manifest to see the real host and which secret goes there.
  # `replaced` says the name now belongs to another connector than the one the block was reviewed against.
  class BlockCalls
    class << self
      def for(project:, definition:)
        uses = definition.manifest.is_a?(Hash) ? definition.manifest["uses"] : nil
        return unless definition.kind == "block" && uses.is_a?(Hash) && uses["transport"] == "rest"

        connector = ApiConnector.for_project(project).find_by(name: uses["connection"].to_s)
        operation = connector&.api_operations&.find_by(name: uses["operation"].to_s)
        return { "resolved" => false } unless operation

        calls = { "resolved" => true, "connector" => connector.name, "operation" => operation.name, "method" => operation.http_method,
                  "path" => operation.path, "host" => connector.host, "effect" => operation.effect, "connectorState" => connector.review_state,
                  "secretBindings" => Rest::SecretBindings.for(auth_config: connector.auth_config, base_url: connector.base_url) }
        replaced?(definition, connector) ? calls.merge("replaced" => true) : calls
      end

      private

      def replaced?(definition, connector)
        bound = definition.connection_binding
        !bound.nil? && bound != [ "ApiConnector", connector.id ]
      end
    end
  end
end
