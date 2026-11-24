# frozen_string_literal: true

class CreateAssetLinks < ActiveRecord::Migration[8.1]
  def change
    create_table :asset_links do |t|
      t.references :company, null: false, foreign_key: { on_delete: :cascade }
      t.references :project, null: false, foreign_key: { on_delete: :cascade }
      t.references :asset, foreign_key: { on_delete: :cascade }
      t.references :workflow_run_asset, foreign_key: { on_delete: :cascade }
      t.string :token_digest, null: false
      t.string :purpose, null: false, limit: 100
      t.datetime :expires_at, null: false
      t.datetime :revoked_at
      t.references :revoked_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.references :created_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.references :step_run, foreign_key: { on_delete: :nullify }
      t.integer :fetch_count, null: false, default: 0
      t.datetime :last_fetched_at
      t.timestamps
    end

    add_index :asset_links, :token_digest, unique: true
    add_check_constraint :asset_links, "num_nonnulls(asset_id, workflow_run_asset_id) = 1", name: "asset_links_one_target"
    add_check_constraint :asset_links, "expires_at > created_at AND expires_at <= created_at + interval '7 days'",
                         name: "asset_links_bounded_lifetime"
  end
end
