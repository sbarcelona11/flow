# frozen_string_literal: true

module Transforms
  # Prepended to the gem's nodes that create or multiply values. Each does nothing unless a Meter is set on the thread,
  # so JMESPath behaves as before for every other caller (aws-sdk shares it).
  module Metering
    module Charged
      def visit(value)
        result = super
        Meter.current&.charge_result(result)
        result
      end
    end

    # Charges the size of the flattened list before building it.
    module Flattened
      def visit(value)
        meter = Meter.current
        return super unless meter

        list = @child.visit(value)
        return nil unless list.respond_to?(:to_ary)

        list = list.to_ary
        meter.charge(elements: list.sum { |item| item.respond_to?(:to_ary) ? item.to_ary.size : 1 })
        list.each_with_object([]) { |item, flat| item.respond_to?(:to_ary) ? flat.concat(item.to_ary) : flat.push(item) }
      end
    end

    CHARGED = [ JMESPath::Nodes::Projection, JMESPath::Nodes::FastArrayProjection, JMESPath::Nodes::FastObjectProjection,
                JMESPath::Nodes::MultiSelectList, JMESPath::Nodes::MultiSelectHash, JMESPath::Nodes::Function ].freeze

    def self.install!
      CHARGED.each { |node| node.prepend(Charged) }
      JMESPath::Nodes::Flatten.prepend(Flattened)
    end
  end
end
