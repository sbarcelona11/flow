# frozen_string_literal: true

module Budgets
  # A cap that was reached. +scope+ is :step, :run (the run's own cap) or :tree (the cap of a run above the one asking),
  # both over the run and every run it started; +run_id+ is the run that carries a :run or :tree cap. +estimate_cents+ is
  # the cost of the call being refused (0 for a running session).
  Exceeded = Data.define(:scope, :cap_cents, :spent_cents, :estimate_cents, :run_id) do
    def initialize(scope:, cap_cents:, spent_cents:, estimate_cents:, run_id: nil) = super

    def message(kind)
      cap = Budgets.format_cents(cap_cents)
      spent = Budgets.format_cents(spent_cents)

      "Budget exceeded: " + case kind
      when :running then "#{subject} spent #{spent} of its #{cap} cap."
      when :refused_start then "#{subject} has spent #{spent} of its #{cap} cap, so it was not started again."
      when :refused_action
        if estimate_cents.to_i.zero?
          "#{subject} has spent #{spent} of its #{cap} cap, so the call was not sent."
        else
          left = Budgets.format_cents([ cap_cents - spent_cents, 0 ].max)
          "this call is estimated at #{Budgets.format_cents(estimate_cents)} and #{subject(:the)} has #{left} left of its #{cap} cap, so it was not sent."
        end
      else raise ArgumentError, "unknown budget message kind: #{kind.inspect}"
      end
    end

    # The runs a refusal fails with it: this run and each run above it up to the one that carries the cap. A step cap fails none.
    def mark_failed(run)
      return if run_id.nil?

      run.lineage.slice_after { |candidate| candidate.id == run_id }.first.each(&:mark_budget_failed!)
    end

    def to_marker
      { "scope" => scope.to_s, "cap_cents" => cap_cents, "spent_cents" => spent_cents, "at" => Time.current.iso8601 }
    end

    private

    def subject(article = :this) = scope == :tree ? "the run tree" : "#{article} #{scope}"
  end
end
