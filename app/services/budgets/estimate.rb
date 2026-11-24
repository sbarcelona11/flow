# frozen_string_literal: true

module Budgets
  # What one call is expected to cost, before it is sent. A quantity that can't be read never lowers the estimate
  # below the operation's flat cost; a quantity too large to price is clamped to the cap, not dropped.
  module Estimate
    NUMERIC_STRING = /\A\d+(\.\d+)?\z/

    module_function

    def cents(operation:, arguments:, block_cents:)
      [ priced(operation, arguments), block_cents ].compact.max&.clamp(0, Budgets::MAX_CENTS)
    end

    def priced(operation, arguments)
      unit = operation.unit_cost_cents
      path = operation.quantity_path
      return operation.cost_cents unless unit && path.present?

      quantity = quantity_at(arguments, path)
      quantity ? unit * quantity : operation.cost_cents
    end

    # The rounded-up quantity, or nil when the value is not a finite number of at least zero.
    def quantity_at(arguments, path)
      value = path.to_s.split(".").reduce(arguments) do |current, segment|
        case current
        when Hash then current[segment]
        when Array then segment.match?(/\A\d+\z/) ? current[segment.to_i] : nil
        end
      end
      case value
      when Integer then value >= 0 ? value : nil
      when Float then value.finite? && value >= 0 ? value.ceil : nil
      when String then value.match?(NUMERIC_STRING) ? BigDecimal(value).ceil : nil
      end
    end
  end
end
