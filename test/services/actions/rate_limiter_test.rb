# frozen_string_literal: true

require "test_helper"

module Actions
  class RateLimiterTest < ActiveSupport::TestCase
    def limit(requests: 2, per_seconds: 60, concurrency: nil)
      Connectors::RateLimit.new(key: "api_connector:1", requests: requests, per_seconds: per_seconds, concurrency: concurrency)
    end

    test "a window admits its limit and refuses the next until it rolls" do
      freeze_time
      assert_equal [ true, true, false ], 3.times.map { RateLimiter.acquire(limit) }
      travel 61.seconds
      assert RateLimiter.acquire(limit)
    end

    test "a refused request is not counted and an old window is pruned" do
      freeze_time
      3.times { RateLimiter.acquire(limit) }
      assert_equal [ 2 ], RateLimitWindow.pluck(:count)
      travel 61.seconds
      RateLimiter.acquire(limit)

      assert_equal [ 1 ], RateLimitWindow.pluck(:count)
    end

    test "keys do not share a budget" do
      other = Connectors::RateLimit.new(key: "api_connector:2", requests: 1, per_seconds: 60, concurrency: nil)

      assert_equal [ true, true, false ], [ RateLimiter.acquire(other), RateLimiter.acquire(limit(requests: 1)), RateLimiter.acquire(other) ]
    end

    test "concurrency refuses while enough jobs are in flight and does not use a slot when it refuses" do
      step_run = create(:step_run)
      create(:action_job, step_run: step_run, state: "processing", rate_limit_key: "api_connector:1", submitted_at: Time.current)
      capped = limit(requests: 10, concurrency: 1)

      assert_not RateLimiter.acquire(capped)
      assert_equal 0, RateLimitWindow.count
      ActionJob.sole.complete!
      assert RateLimiter.acquire(capped)
    end

    test "a processing job past its deadline no longer holds a concurrency slot" do
      create(:action_job, state: "processing", rate_limit_key: "api_connector:1", submitted_at: 2.hours.ago,
                          deadline_at: 1.minute.ago)
      capped = limit(requests: 10, concurrency: 1)

      assert RateLimiter.acquire(capped)
    end

    test "a rollback gives the slot back" do
      ActiveRecord::Base.transaction(requires_new: true) do
        assert RateLimiter.acquire(limit(requests: 1))
        raise ActiveRecord::Rollback
      end

      assert RateLimiter.acquire(limit(requests: 1))
    end

    test "acquire_request counts the window but not concurrency" do
      freeze_time
      capped = limit(requests: 2, concurrency: 1)
      step_run = create(:step_run)
      create(:action_job, step_run: step_run, state: "processing", rate_limit_key: "api_connector:1", submitted_at: Time.current)

      assert_equal [ true, true, false ], 3.times.map { RateLimiter.acquire_request(capped) }
      assert_equal [ 2 ], RateLimitWindow.pluck(:count)
      travel 61.seconds
      assert RateLimiter.acquire_request(capped)
    end
  end
end
