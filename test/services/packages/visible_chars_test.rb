# frozen_string_literal: true

require "test_helper"

class Packages::VisibleCharsTest < ActiveSupport::TestCase
  test "bidi controls and other control or format characters become visible markers" do
    assert_equal "a\\u{202E}b\\u{2066}c\\u{200E}d\\u{200F}e\\u{061C}f\\u{0000}g\\u{200B}h", Packages::VisibleChars.call("a‮b⁦c‎d‏e؜f\0g​h")
  end

  test "tab, newline and ordinary text are left alone" do
    assert_equal "a\tb\nc é 日本", Packages::VisibleChars.call("a\tb\nc é 日本")
  end

  test "nil is an empty string and invalid bytes do not raise" do
    assert_equal "", Packages::VisibleChars.call(nil)
    assert_nothing_raised { Packages::VisibleChars.call("ab\xFFc".b.force_encoding(Encoding::UTF_8)) }
  end
end
