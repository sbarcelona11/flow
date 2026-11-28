# frozen_string_literal: true

module Connectors
  module Transports
    # Evaluates an expression over the step's arguments. It has no connection and makes no call, so it is always a read.
    class Transform < Transport
      NAME = "Transform data"

      transport :transform, target: "transform", position: 4

      def connections(_project) = []

      def connection_for(_kind_config, project) = project

      def operations(_connection)
        [ Operation.new(key: "transform", name: NAME, description: nil, input_schema: { "type" => "object" }, output_schema: nil,
                        base_effect: "read", drifted: false) ]
      end

      def owner(_connection) = NAME

      def label(_connection, _operation) = NAME

      def target_name(_connection, _operation) = NAME

      def scope_of(project) = project

      def connection_of(action_call) = action_call.project

      def target_attributes(_connection, _operation) = {}

      def config_label(_kind_config, _project) = NAME

      def call(connection:, operation:, arguments:, context:)
        format = context.kind_config["output_format"]
        outcome = Transforms::Evaluator.call(expression: context.kind_config["expression"], inputs: arguments, format: format)
        return Result.new(error: outcome.error) if outcome.error

        value = outcome.value
        return Result.new(ok: true, structured: value) if format != "text" && (value.is_a?(Array) || value.is_a?(Hash))

        Result.new(ok: true, text: format == "text" ? value : JSON.generate(value))
      end
    end
  end
end
