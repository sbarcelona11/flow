# frozen_string_literal: true

module Actions
  # Takes one send from a connector's budget, in the database so every worker shares it. The slot is a row in a fixed
  # window incremented by a single upsert, so two workers racing for the last slot get one between them. It runs inside
  # the caller's transaction: a rollback gives the slot back.
  module RateLimiter
    LOCK_CLASS = 7_302

    module_function

    def acquire(limit, now: Time.current)
      lock_key(limit) if limit.concurrency
      return false if limit.concurrency && in_flight(limit, now) >= limit.concurrency

      take_from_window(limit, now)
    end

    def acquire_request(limit, now: Time.current) = take_from_window(limit, now)

    def take_from_window(limit, now)
      window = Time.zone.at((now.to_i / limit.per_seconds) * limit.per_seconds)
      prune(limit.key, window)
      take(limit, window)
    end

    def take(limit, window)
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, limit.key, window, limit.requests ])
        INSERT INTO rate_limit_windows (key, window_started_at, count) VALUES (?, ?, 1)
        ON CONFLICT (key, window_started_at) DO UPDATE SET count = rate_limit_windows.count + 1
        WHERE rate_limit_windows.count < ?
        RETURNING count
      SQL
      ApplicationRecord.connection.select_value(sql).present?
    end

    # Older windows of the key can no longer admit or refuse anything.
    def prune(key, window)
      RateLimitWindow.where(key: key).where(window_started_at: ...window).delete_all
    end

    # A job that has been admitted and not finished holds a slot, including one whose submit is still in flight. The
    # transaction-scoped lock makes the count and the admission one step per key. A job past its own deadline can no
    # longer be legitimately sending, so a job nobody closed (its workflow is gone) frees its slot at its deadline.
    def in_flight(limit, now)
      ActionJob.where(rate_limit_key: limit.key, state: "processing").where("deadline_at > ?", now).count
    end

    def lock_key(limit)
      ApplicationRecord.connection.execute(
        ApplicationRecord.sanitize_sql_array([ "SELECT pg_advisory_xact_lock(?, hashtext(?))", LOCK_CLASS, limit.key ])
      )
    end
  end
end
