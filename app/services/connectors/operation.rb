# frozen_string_literal: true

module Connectors
  # cost_cents is what one call is estimated to cost; nil means the transport declares none. With unit_cost_cents and
  # quantity_path the estimate is that many cents per unit found at the path in the call's arguments.
  Operation = Data.define(:key, :name, :description, :input_schema, :output_schema, :base_effect, :drifted, :cost_cents,
                          :unit_cost_cents, :quantity_path) do
    def initialize(cost_cents: nil, unit_cost_cents: nil, quantity_path: nil, **attributes) = super
  end
end
