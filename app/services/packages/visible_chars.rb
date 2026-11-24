# frozen_string_literal: true

module Packages
  # Partner text shown to an administrator deciding on it: bidirectional overrides and other control or format characters
  # (Trojan Source) would reorder or hide what is read, so each one is shown as its `\u{XXXX}` code. Tab and newline stay.
  module VisibleChars
    HIDDEN = /(?![\t\n])[\p{Cc}\p{Cf}]/

    module_function

    def call(string)
      string.to_s.scrub.gsub(HIDDEN) { |char| format("\\u{%04X}", char.ord) }
    end
  end
end
