# frozen_string_literal: true

module Modules
  module Composite
    # How the extractors name what they cut out of a workflow: a stable, unique, ASCII key from a step name.
    module Naming
      private

      # `base`, else `base_2`, `base_3`, ...: the counter advances whatever is taken, so it always terminates.
      def first_free(base)
        return base unless yield(base)

        (2..).lazy.map { |n| "#{base}_#{n}" }.find { |candidate| !yield(candidate) }
      end

      def slug_of(text, joiner, fallback:)
        plain = text.to_s.unicode_normalize(:nfkd).gsub(/[^\x00-\x7F]/, "").downcase.gsub(/[^a-z0-9]+/, joiner).gsub(/\A#{joiner}+|#{joiner}+\z/, "")
        plain = "#{fallback}#{joiner}#{plain}" if plain.match?(/\A\d/)
        plain.presence || fallback
      end
    end
  end
end
