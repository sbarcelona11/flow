# frozen_string_literal: true

# Activities::Templates::SyncCatalogActivity
# Mirrors the public templates repository. Driven by
# `Workflows::TemplatesCatalogSyncWorkflow` on an hourly Temporal schedule.
#
# A run at an already-mirrored commit is two cheap requests and no writes, so
# the cadence is about how soon a merged template appears, not about load.
module Activities
  module Templates
    class SyncCatalogActivity < ::Activities::Base
      # The activity's start_to_close is 300 s; a source is not started after this many seconds, so a few slow sources
      # cannot starve the rest and the activity still returns before Temporal times it out.
      SOURCE_TIME_BUDGET = 240

      def initialize(time_budget: SOURCE_TIME_BUDGET, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        super()
        @time_budget = time_budget
        @clock = clock
      end

      def run(_input = nil)
        started = @clock.call
        result = ::Templates::CatalogSync.call

        log(:info, "templates catalog sync #{result}")
        result.skipped.each { |skip| log(:warn, "templates catalog skipped #{skip[:identifier]}: #{skip[:reason]}") }
        {
          commit_sha: result.commit_sha,
          upserted: result.upserted,
          skipped: result.skipped.pluck(:identifier),
          revoked: result.revoked,
          unchanged: result.unchanged,
          sources: sources_by_staleness.map { |source| @clock.call - started >= @time_budget ? not_attempted(source) : sync_source(source) }
        }
      end

      private

      def sources_by_staleness = CatalogSource.active.order(Arel.sql("last_synced_at ASC NULLS FIRST"), :id)

      def not_attempted(source)
        log(:warn, "templates catalog source #{source.namespace} not attempted: time budget")
        { namespace: source.namespace, commit_sha: nil, upserted: 0, skipped: [], revoked: 0, unchanged: false, error: "not attempted: time budget" }
      end

      def sync_source(source)
        result = begin
          ::Templates::CatalogSync.call(source: source)
        rescue StandardError => e
          fail_source(source, e)
        end
        result.skipped.each { |skip| log(:warn, "templates catalog skipped #{skip[:identifier]}: #{skip[:reason]}") }
        log(:info, "templates catalog source #{source.namespace} #{result}")
        {
          namespace: source.namespace,
          commit_sha: result.commit_sha,
          upserted: result.upserted,
          skipped: result.skipped.pluck(:identifier),
          revoked: result.revoked,
          unchanged: result.unchanged,
          error: result.error
        }
      end

      def fail_source(source, error)
        message = "#{error.class.name.demodulize}: #{error.message.lines.first.to_s.strip}".truncate(1000)
        log(:error, "templates catalog source #{source.namespace} failed: #{message}")
        source.update_columns(last_synced_at: Time.current, last_error: message)
        ::Templates::CatalogSync::Result.new(commit_sha: nil, upserted: 0, skipped: [], revoked: 0, unchanged: false, error: message)
      end
    end
  end
end
