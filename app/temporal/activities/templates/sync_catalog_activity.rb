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
      def run(_input = nil)
        result = ::Templates::CatalogSync.call

        log(:info, "templates catalog sync #{result}")
        result.skipped.each { |skip| log(:warn, "templates catalog skipped #{skip[:identifier]}: #{skip[:reason]}") }
        {
          commit_sha: result.commit_sha,
          upserted: result.upserted,
          skipped: result.skipped.pluck(:identifier),
          revoked: result.revoked,
          unchanged: result.unchanged,
          sources: CatalogSource.active.order(:id).map { |source| sync_source(source) }
        }
      end

      private

      def sync_source(source)
        result = begin
          ::Templates::CatalogSync.call(source: source)
        rescue StandardError => e
          fail_source(source, e)
        end
        result.skipped.each { |skip| log(:warn, "templates catalog skipped #{source.namespace}/#{skip[:identifier]}: #{skip[:reason]}") }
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
