# frozen_string_literal: true

class CreatePackageVersions < ActiveRecord::Migration[8.1]
  def change
    create_table :package_versions do |t|
      t.references :company, foreign_key: { on_delete: :cascade }
      t.string :namespace, null: false
      t.string :slug, null: false
      t.integer :version, null: false
      t.string :kind, null: false
      t.string :name, null: false
      t.text :summary
      t.jsonb :definition, null: false, default: {}
      t.jsonb :files, null: false, default: {}
      t.string :package_digest, null: false
      t.string :commit_sha
      t.references :published_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.references :source_project, foreign_key: { to_table: :projects, on_delete: :nullify }
      t.datetime :revoked_at
      t.string :revocation_kind
      t.text :revocation_reason
      t.references :revoked_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.integer :install_count, null: false, default: 0
      t.timestamps
    end

    add_index :package_versions, "COALESCE(company_id, 0), namespace, slug, version",
              unique: true, name: "index_package_versions_on_catalog_and_version"
    add_check_constraint :package_versions, "(company_id IS NULL) = (commit_sha IS NOT NULL)", name: "package_versions_source"
    add_check_constraint :package_versions, "(revoked_at IS NULL) = (revocation_kind IS NULL)", name: "package_versions_revocation"
    add_check_constraint :package_versions, "revocation_kind IS NULL OR revocation_kind IN ('withdrawn', 'revoked')",
                         name: "package_versions_revocation_kind"
  end
end
