# frozen_string_literal: true

class AddRateLimits < ActiveRecord::Migration[8.1]
  def change
    add_column :api_connectors, :rate_limit, :jsonb

    create_table :rate_limit_windows do |t|
      t.string :key, null: false
      t.datetime :window_started_at, null: false
      t.integer :count, null: false, default: 0
    end
    add_index :rate_limit_windows, %i[key window_started_at], unique: true
  end
end
