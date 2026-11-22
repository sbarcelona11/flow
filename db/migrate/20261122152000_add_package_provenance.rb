# frozen_string_literal: true

class AddPackageProvenance < ActiveRecord::Migration[8.1]
  ORIGIN_TABLES = %i[api_connectors api_operations module_definitions mcp_servers].freeze
  PROVENANCE_TABLES = %i[api_connectors api_operations module_definitions].freeze

  def up
    ORIGIN_TABLES.each do |table|
      remove_check_constraint table, name: "#{table}_origin"
      add_check_constraint table, "origin IN ('web', 'builder', 'mcp', 'package')", name: "#{table}_origin"
    end

    PROVENANCE_TABLES.each do |table|
      add_reference table, :template_install, foreign_key: { on_delete: :nullify }
      add_column table, :package_revoked_at, :datetime
      add_check_constraint table, "NOT enabled OR package_revoked_at IS NULL", name: "#{table}_package_revoked_disabled"
    end
    add_column :api_connectors, :package_key, :string
    add_column :module_definitions, :source_digest, :string

    add_reference :template_installs, :package_version, foreign_key: { on_delete: :restrict }
    add_reference :template_installs, :required_by, foreign_key: { to_table: :template_installs, on_delete: :nullify }
    add_reference :template_installs, :upgraded_from, foreign_key: { to_table: :template_installs, on_delete: :nullify }
    add_reference :template_installs, :uninstalled_by, foreign_key: { to_table: :users, on_delete: :nullify }
    add_column :template_installs, :uninstalled_at, :datetime

    backfill
  end

  def down
    remove_column :template_installs, :uninstalled_at
    remove_reference :template_installs, :uninstalled_by, foreign_key: { to_table: :users }
    remove_reference :template_installs, :upgraded_from, foreign_key: { to_table: :template_installs }
    remove_reference :template_installs, :required_by, foreign_key: { to_table: :template_installs }
    remove_reference :template_installs, :package_version, foreign_key: true

    remove_column :module_definitions, :source_digest
    remove_column :api_connectors, :package_key
    PROVENANCE_TABLES.each do |table|
      remove_check_constraint table, name: "#{table}_package_revoked_disabled"
      remove_column table, :package_revoked_at
      remove_reference table, :template_install, foreign_key: true
    end

    ORIGIN_TABLES.each do |table|
      remove_check_constraint table, name: "#{table}_origin"
      add_check_constraint table, "origin IN ('web', 'builder', 'mcp')", name: "#{table}_origin"
    end
  end

  # One public version per mirrored template, then each install points at the version it came from. A mirrored row that
  # was already revoked becomes `withdrawn` when the sync's own removal reason explains it, and `revoked` otherwise.
  def backfill
    execute <<~SQL.squish
      INSERT INTO package_versions (namespace, slug, version, kind, name, summary, definition, files, package_digest, commit_sha,
                                    revoked_at, revocation_kind, revocation_reason, install_count, created_at, updated_at)
      SELECT namespace, slug, version, kind, name, summary, definition, files, package_digest, commit_sha,
             revoked_at,
             CASE WHEN revoked_at IS NULL THEN NULL
                  WHEN revocation_reason = 'Removed from the templates repository.' THEN 'withdrawn'
                  ELSE 'revoked' END,
             revocation_reason, install_count, created_at, updated_at
      FROM catalog_templates
      ON CONFLICT DO NOTHING
    SQL
    execute <<~SQL.squish
      UPDATE template_installs
      SET package_version_id = package_versions.id
      FROM package_versions
      WHERE package_versions.company_id IS NULL
        AND package_versions.namespace = template_installs.namespace
        AND package_versions.slug = template_installs.slug
        AND package_versions.version = template_installs.version
        AND package_versions.package_digest = template_installs.package_digest
    SQL
  end
end
