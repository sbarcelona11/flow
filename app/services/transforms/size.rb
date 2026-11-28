# frozen_string_literal: true

module Transforms
  # A JSON byte estimate that stops as soon as it is past the limit, so measuring a huge value costs no more than the limit.
  module Size
    module_function

    def over?(value, limit)
      total = 0
      pending = [ value ]
      until pending.empty?
        item = pending.pop
        total += weigh(item, pending)
        return true if total > limit
      end
      false
    end

    def weigh(item, pending)
      case item
      when String then item.bytesize + 2
      when nil, true then 4
      when false then 5
      when Numeric then item.to_s.bytesize
      when Array
        pending.concat(item)
        2 + item.size
      when Hash
        item.each_value { |entry| pending << entry }
        2 + item.sum { |key, _| key.to_s.bytesize + 4 }
      else item.to_s.bytesize + 2
      end
    end
    private_class_method :weigh
  end
end
