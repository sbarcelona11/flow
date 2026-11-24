# frozen_string_literal: true

require "test_helper"

module Actions
  class RateLimiterConcurrencyTest < ActiveSupport::TestCase
    self.use_transactional_tests = false

    test "connections racing for the last slot get exactly one" do
      key = "race:#{SecureRandom.hex(4)}"
      limit = Connectors::RateLimit.new(key: key, requests: 1, per_seconds: 3600, concurrency: nil)
      gate = Queue.new
      threads = 6.times.map do
        Thread.new do
          gate.pop
          ActiveRecord::Base.connection_pool.with_connection { RateLimiter.acquire(limit) }
        end
      end
      6.times { gate << true }

      assert_equal [ true ], threads.map(&:value).select { |granted| granted }
      assert_equal [ 1 ], RateLimitWindow.where(key: key).pluck(:count)
    ensure
      threads&.each(&:join)
      RateLimitWindow.where(key: key).delete_all
    end
  end
end
