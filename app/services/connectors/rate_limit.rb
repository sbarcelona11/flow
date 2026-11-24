# frozen_string_literal: true

module Connectors
  # A provider's request budget, as a transport reports it: `requests` per `per_seconds`, and optionally at most
  # `concurrency` jobs in flight. `key` names the budget, so every operation of one connector shares it.
  RateLimit = Data.define(:key, :requests, :per_seconds, :concurrency)
end
