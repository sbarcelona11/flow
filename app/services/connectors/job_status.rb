# frozen_string_literal: true

module Connectors
  JobStatus = Data.define(:state, :error, :result, :transient, :reported_cost_cents, :file) do
    def initialize(state:, error: nil, result: nil, transient: false, reported_cost_cents: nil, file: false) = super
  end

  JobStatus::STATES = %w[running done failed].freeze
end
