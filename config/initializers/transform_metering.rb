# frozen_string_literal: true

# Prepended to the gem's nodes that create or multiply values, so a transform's evaluation can be bounded as it builds
# (see Transforms::Meter). Installed once at boot, here and not in app/, because the gem's classes are never reloaded
# and a prepend that named a reloaded constant would raise on every later JMESPath call in the process. The hooks reach
# the meter only through the thread-local symbol, and do nothing when it is unset, so aws-sdk's use of JMESPath is unchanged.
module TransformMetering
  KEY = :transforms_meter

  module Charged
    def visit(value)
      result = super
      Thread.current[KEY]&.charge_result(result)
      result
    end
  end

  module Flattened
    def visit(value)
      meter = Thread.current[KEY]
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
    CHARGED.each { |node| node.prepend(Charged) unless node.instance_method(:visit).owner == Charged }
    JMESPath::Nodes::Flatten.prepend(Flattened) unless JMESPath::Nodes::Flatten.instance_method(:visit).owner == Flattened
  end

  install!
end
