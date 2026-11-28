# frozen_string_literal: true

require "test_helper"

class Transforms::ExpressionTest < ActiveSupport::TestCase
  test "a valid expression has no errors" do
    assert_equal [], Transforms::Expression.errors("rows[?region=='EU']")
  end

  test "unknown functions are refused at save" do
    assert_match(/\AThe expression can't be read at character \d+: unknown function env\(\)/, Transforms::Expression.errors("env('HOME')").sole)
  end

  test "the size limits come first" do
    assert_equal [ "The expression must be at most 4 KB." ], Transforms::Expression.errors("a" * 4097)
    assert_equal [ "The expression must have at most 256 parts." ], Transforms::Expression.errors(([ "a" ] * 129).join("."))
  end

  test "parse! raises Invalid with the position" do
    error = assert_raises(Transforms::Expression::Invalid) { Transforms::Expression.parse!("foo bar") }

    assert_match(/\AThe expression can't be read at character 5: /, error.message)
  end
end
