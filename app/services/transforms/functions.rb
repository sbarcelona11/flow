# frozen_string_literal: true

module Transforms
  # Registered in JMESPath's process-wide function table by config/initializers/transform_functions.rb.
  module Functions
    FORMAT_DIRECTIVES = %w[Y m d e B b A a H M j G V %].freeze

    class Base < JMESPath::Nodes::Function
      private

      def numbers?(*values) = values.all?(Numeric)
    end

    class Round < Base
      def call(args)
        return maybe_raise JMESPath::Errors::InvalidArityError, "function round() expects two arguments" unless args.count == 2

        number, digits = args
        return maybe_raise JMESPath::Errors::InvalidTypeError, "function round() expects a number" unless number.is_a?(Numeric)
        unless digits.is_a?(Integer) && (0..10).cover?(digits)
          return maybe_raise JMESPath::Errors::InvalidValueError, "function round() expects digits to be an integer from 0 to 10"
        end

        number.round(digits)
      end
    end

    class Diff < Base
      def call(args)
        return maybe_raise JMESPath::Errors::InvalidArityError, "function diff() expects two arguments" unless args.count == 2
        return maybe_raise JMESPath::Errors::InvalidTypeError, "function diff() expects numbers" unless numbers?(*args)

        args[0] - args[1]
      end
    end

    class PctChange < Base
      def call(args)
        return maybe_raise JMESPath::Errors::InvalidArityError, "function pct_change() expects two arguments" unless args.count == 2
        return maybe_raise JMESPath::Errors::InvalidTypeError, "function pct_change() expects numbers" unless numbers?(*args)

        from, to = args
        from.zero? ? nil : (to - from).fdiv(from) * 100.0
      end
    end

    class FormatDate < Base
      def call(args)
        return maybe_raise JMESPath::Errors::InvalidArityError, "function format_date() expects two arguments" unless args.count == 2

        text, pattern = args
        unless text.respond_to?(:to_str) && pattern.respond_to?(:to_str)
          return maybe_raise JMESPath::Errors::InvalidTypeError, "function format_date() expects two strings"
        end

        pattern = pattern.to_str
        pattern.scan(/%(.?)/m) do |(directive)|
          unless FORMAT_DIRECTIVES.include?(directive)
            return maybe_raise JMESPath::Errors::InvalidValueError, "format_date can't use %#{directive}"
          end
        end
        parse(text.to_str).strftime(pattern)
      end

      private

      def parse(text)
        DateTime.iso8601(text)
      rescue ArgumentError
        raise JMESPath::Errors::InvalidValueError, "format_date expects an ISO 8601 date or time"
      end
    end

    class BoundedToString < JMESPath::Nodes::ToStringFunction
      def call(args)
        limit = Thread.current[Evaluator::BUDGET]
        raise Evaluator::TooLarge if limit && args.count == 1 && Size.over?(args.first, limit)

        super
      end
    end

    class BoundedJoin < JMESPath::Nodes::JoinFunction
      def call(args)
        limit = Thread.current[Evaluator::BUDGET]
        raise Evaluator::TooLarge if limit && args.count == 2 && joined_over?(args[0], args[1], limit)

        super
      end

      private

      def joined_over?(glue, values, limit)
        return false unless glue.respond_to?(:to_str) && values.respond_to?(:to_ary)

        list = values.to_ary
        return false unless list.all? { |value| value.respond_to?(:to_str) }

        list.sum { |value| value.to_str.bytesize } + (glue.to_str.bytesize * [ list.size - 1, 0 ].max) > limit
      end
    end

    REGISTRY = {
      "round" => Round, "diff" => Diff, "pct_change" => PctChange, "format_date" => FormatDate,
      "to_string" => BoundedToString, "join" => BoundedJoin
    }.freeze

    def self.register!
      JMESPath::Nodes::Function::FUNCTIONS.merge!(REGISTRY)
      Metering.install!
    end
  end
end
