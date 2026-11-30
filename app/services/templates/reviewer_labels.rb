# frozen_string_literal: true

module Templates
  # The reviewer role a person types for an approval, on its way into a published package. The label is free text
  # that ends up in the package, so it is cut to a bounded plain line, and only a step id (never a reviewer) keys it.
  module ReviewerLabels
    MAX = 80

    # { step id (Integer or digit string) => label } in, { Integer step id => plain label } out; anything else is dropped.
    def self.clean(raw)
      raw = raw.to_unsafe_h if raw.respond_to?(:to_unsafe_h)
      return {} unless raw.is_a?(Hash)

      raw.each_with_object({}) do |(key, value), labels|
        id = Integer(key.to_s, 10, exception: false)
        label = plain(value)
        labels[id] = label if id && label
      end
    end

    def self.plain(value)
      return unless value.is_a?(String)

      text = value.scrub("").gsub(/[\t\n\r]+/, " ").gsub(/[[:cntrl:]\p{Cf}]/, "").squish.first(MAX).strip
      text.presence
    end
  end
end
