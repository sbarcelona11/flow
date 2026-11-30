# frozen_string_literal: true

module Actions
  class Catalog
    Target = Data.define(:type, :mcp_server_id, :server_name, :tool, :tool_id, :api_operation_id, :name, :description,
                         :input_schema, :base_effect, :drifted, :http_method, :path, :cost_cents, :unit_cost_cents,
                         :quantity_path, :async, :needs_connection, :response_file)

    Resolved = Data.define(:transport, :connection, :operation)

    NO_REFERENCES = { mcp_server_id: nil, tool: nil, tool_id: nil, api_operation_id: nil, http_method: nil, path: nil,
                      async: nil, needs_connection: false, response_file: nil }.freeze

    # @param include_awaiting_review [Boolean] also resolve targets that wait for their first review (C12). Only the
    #   save-time checks pass it; a run resolves enabled targets only.
    def initialize(project, include_awaiting_review: false)
      @project = project
      @include_awaiting_review = include_awaiting_review
    end

    def targets
      transports.flat_map do |transport|
        transport.connections(@project).flat_map do |connection|
          transport.operations(connection).map { |operation| target_for(transport, connection, operation) }
        end
      end
    end

    def find(kind_config)
      resolved = resolve(kind_config)
      resolved && target_for(resolved.transport, resolved.connection, resolved.operation)
    end

    def resolve(kind_config)
      config = kind_config.to_h
      transport = transport_for(config["target"])
      connection = transport&.connection_for(config, @project)
      connection ||= transport.awaiting_connection_for(config, @project) if transport && @include_awaiting_review
      operation = connection && transport.find_operation(connection, config)
      operation && Resolved.new(transport, connection, operation)
    end

    # The target exists but waits for review, so a step may name it and a run may not.
    def awaiting_review?(kind_config)
      config = kind_config.to_h
      transport = transport_for(config["target"])
      return false if transport.nil? || transport.connection_for(config, @project)

      connection = transport.awaiting_connection_for(config, @project)
      !connection.nil? && !transport.find_operation(connection, config).nil?
    end

    def awaiting_tool_list?(kind_config)
      config = kind_config.to_h
      transport = transport_for(config["target"])
      !transport.nil? && transport.awaiting_operations?(config, @project)
    end

    def unavailable_reason(kind_config)
      config = kind_config.to_h
      transport = transport_for(config["target"])
      transport&.unavailable_reason(config, @project)
    end

    def target_for(transport, connection, operation)
      Target.new(**NO_REFERENCES, **transport.target_attributes(connection, operation),
                 needs_connection: needs_connection?(transport, connection),
                 type: transport.class.transport_target, server_name: transport.owner(connection), name: operation.name,
                 description: operation.description, input_schema: operation.input_schema,
                 base_effect: operation.base_effect, drifted: operation.drifted, cost_cents: operation.cost_cents,
                 unit_cost_cents: operation.unit_cost_cents, quantity_path: operation.quantity_path)
    end

    private

    def needs_connection?(transport, connection)
      @needs_connection ||= {}
      key = [ transport.class, connection.try(:api_connector_id) || connection.id ]
      return @needs_connection[key] if @needs_connection.key?(key)

      @needs_connection[key] = transport.needs_connection?(connection)
    end

    def transports = Connectors::Registry.keys.map { |key| Connectors::Registry.fetch(key).new }

    def transport_for(target)
      Connectors::Registry.for_target(target).new
    rescue Connectors::Registry::Unknown
      nil
    end
  end
end
