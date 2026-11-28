# frozen_string_literal: true

module Transforms
  # Runs one JMESPath expression over named inputs. The inputs are data: nothing in them is ever evaluated.
  module Evaluator
    BUDGET = :transforms_budget
    Outcome = Data.define(:value, :error)

    class TooLarge < StandardError; end
    class Deadline < Exception; end # rubocop:disable Lint/InheritException

    module_function

    def call(expression:, inputs:, format:, timeout_seconds: 5)
      Thread.current[BUDGET] = Step::ACTION_OUTPUT_MAX_BYTES
      Timeout.timeout(timeout_seconds, Deadline) { evaluate(expression, inputs, format) }
    rescue Expression::Invalid => e
      failure(e.message)
    rescue TooLarge
      failure("The result is over 10 MB.")
    rescue Deadline
      failure("The expression took longer than #{timeout_seconds} seconds.")
    rescue StandardError => e
      failure("The expression failed: #{e.message}.")
    ensure
      Thread.current[BUDGET] = nil
    end

    def evaluate(expression, inputs, format)
      return failure("The inputs are over 1 MB together.") if Size.over?(inputs, Step::ACTION_OUTPUT_INPUT_MAX_BYTES)

      value = Expression.parse!(expression).optimize.visit(inputs)
      raise TooLarge if Size.over?(value, Step::ACTION_OUTPUT_MAX_BYTES)

      Outcome.new(value: format == "text" && !value.is_a?(String) ? JSON.generate(value) : value, error: nil)
    end

    def failure(message) = Outcome.new(value: nil, error: message)

    private_class_method :evaluate, :failure
  end
end
