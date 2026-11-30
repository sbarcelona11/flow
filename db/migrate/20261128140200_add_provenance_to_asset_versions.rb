# frozen_string_literal: true

class AddProvenanceToAssetVersions < ActiveRecord::Migration[8.1]
  def change
    add_column :asset_versions, :provenance, :jsonb
  end
end
