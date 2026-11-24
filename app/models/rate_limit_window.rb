# frozen_string_literal: true

# One fixed window of a rate limit's budget: how many sends the key has used since `window_started_at`.
# Actions::RateLimiter owns every write.
class RateLimitWindow < ApplicationRecord
  validates :key, :window_started_at, presence: true
end
