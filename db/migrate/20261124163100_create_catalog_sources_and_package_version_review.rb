# frozen_string_literal: true

class CreateCatalogSourcesAndPackageVersionReview < ActiveRecord::Migration[8.1]
  def change
    create_table :catalog_sources do |t|
      t.string :namespace, null: false
      t.string :repository, null: false
      t.string :branch, null: false, default: "main"
      t.string :status, null: false, default: "active"
      t.boolean :review_required, null: false, default: true
      t.string :display_name
      t.string :url
      t.string :owners, array: true, null: false, default: []
      t.boolean :verified, null: false, default: false
      t.string :last_commit_sha
      t.datetime :last_synced_at
      t.text :last_error
      t.references :created_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :suspended_at
      t.text :suspension_reason
      t.timestamps
      t.index :namespace, unique: true
    end
    add_check_constraint :catalog_sources, "status IN ('active','suspended')", name: "catalog_sources_status_valid"

    change_table :package_versions do |t|
      t.string :review_state, null: false, default: "approved"
      t.references :reviewed_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :reviewed_at
      t.text :review_note
    end
    add_check_constraint :package_versions, "review_state IN ('held','approved','rejected')", name: "package_versions_review_state"
  end
end
