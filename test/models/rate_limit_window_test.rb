# frozen_string_literal: true

require "test_helper"

class RateLimitWindowTest < ActiveSupport::TestCase
  test "a key has one row per window" do
    at = Time.zone.at(1_800_000_000)
    RateLimitWindow.create!(key: "api_connector:1", window_started_at: at, count: 1)

    assert_raises(ActiveRecord::RecordNotUnique) { RateLimitWindow.create!(key: "api_connector:1", window_started_at: at, count: 1) }
    assert RateLimitWindow.new(key: "api_connector:1", window_started_at: at + 60).valid?
  end
end
