# frozen_string_literal: true

require "test_helper"

class Transforms::SizeTest < ActiveSupport::TestCase
  test "it estimates the JSON bytes and stops past the limit" do
    value = { "a" => [ "xx", 1, true, nil, { "b" => 2.5 } ] }

    assert_not Transforms::Size.over?(value, value.to_json.bytesize + 10)
    assert Transforms::Size.over?(value, 5)
    assert Transforms::Size.over?("x" * 100, 99)
  end

  test "a shared value counts each time it appears" do
    big = "x" * 1000

    assert Transforms::Size.over?([ big ] * 11, 10_000)
  end
end
