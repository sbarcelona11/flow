# frozen_string_literal: true

class AddLastSkippedToCatalogSources < ActiveRecord::Migration[8.1]
  def change
    add_column :catalog_sources, :last_skipped, :jsonb, default: [], null: false
  end
end
