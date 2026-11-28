# frozen_string_literal: true

module Transforms
  # What one evaluation may build in total. The per-call 10 MB check cannot see many small steps add up, and a single
  # flatten or sort is one C call that no deadline can interrupt, so the nodes that create values debit this first.
  class Meter
    KEY = TransformMetering::KEY
    MAX_ELEMENTS = 2_000_000
    MAX_BYTES = 5 * Step::ACTION_OUTPUT_MAX_BYTES

    HASH_ENTRY_WEIGHT = 2

    attr_reader :elements, :bytes

    def self.current = Thread.current[KEY]

    def initialize
      @elements = 0
      @bytes = 0
    end

    def charge(elements: 0, bytes: 0)
      raise Evaluator::TooLarge if @elements + elements > MAX_ELEMENTS || @bytes + bytes > MAX_BYTES

      @elements += elements
      @bytes += bytes
    end

    def charge_result(value)
      case value
      when Array then charge(elements: 1 + value.size)
      when Hash then charge(elements: 1 + (HASH_ENTRY_WEIGHT * value.size))
      when String then charge(bytes: value.bytesize)
      end
    end
  end
end
