# frozen_string_literal: true

module Packages
  # Disables what a revoked package version installed. Enqueued by Templates::CatalogSync with the ids of the versions it
  # just revoked.
  class RevocationSweepJob < ApplicationJob
    queue_as :default

    def perform(package_version_ids); end
  end
end
