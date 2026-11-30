# frozen_string_literal: true

module Connectors
  module Transports
    # Evaluates a yes/no expression over the step's arguments. It has no connection and makes no call, so it is always a read.
    class Condition < Transport
      NAME = "Condition"

      transport :condition, target: "condition", position: 6

      def connections(_project) = []

      def connection_for(_kind_config, project) = project

      def operations(_connection)
        [ Operation.new(key: "condition", name: NAME, description: nil, input_schema: { "type" => "object" }, output_schema: nil,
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
        outcome = Transforms::Evaluator.call(expression: context.kind_config["expression"], inputs: arguments, format: "json")
        return Result.new(error: outcome.error) if outcome.error

        value = outcome.value
        return Result.new(ok: true, structured: { "result" => value }) if [ true, false ].include?(value)

        Result.new(error: "The condition gave #{describe(value)}, not true or false")
      end

      private

      def describe(value)
        case value
        when Numeric then "a number"
        when String then "text"
        when Array then "a list"
        when Hash then "a record"
        else "nothing"
        end
      end
    end
  end
end
