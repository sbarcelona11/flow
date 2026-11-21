# frozen_string_literal: true

class AddAuthoringReviewToMCPServers < ActiveRecord::Migration[8.1]
  def up
    add_column :mcp_servers, :origin, :string
    add_column :mcp_servers, :created_by_id, :bigint
    add_column :mcp_servers, :origin_session_id, :bigint
    add_column :mcp_servers, :reviewed_by_id, :bigint
    add_column :mcp_servers, :reviewed_at, :datetime
    add_column :mcp_servers, :rejected_at, :datetime
    add_column :mcp_servers, :rejected_by_id, :bigint

    execute <<~SQL.squish
      UPDATE mcp_servers
      SET origin = CASE first_version.source WHEN 'builder' THEN 'builder' WHEN 'mcp' THEN 'mcp' WHEN 'api' THEN 'mcp' ELSE 'web' END,
          created_by_id = (SELECT users.id FROM users WHERE users.id = first_version.author_id),
          origin_session_id = first_version.terminal_session_id
      FROM (
        SELECT DISTINCT ON (versionable_id) versionable_id, source, author_id, terminal_session_id
        FROM entity_versions
        WHERE versionable_type = 'MCPServer'
        ORDER BY versionable_id, number
      ) AS first_version
      WHERE first_version.versionable_id = mcp_servers.id
    SQL
    execute "UPDATE mcp_servers SET origin = 'web' WHERE origin IS NULL"
    execute "UPDATE mcp_servers SET reviewed_at = created_at WHERE enabled OR origin = 'web'"

    change_column_null :mcp_servers, :origin, false
    add_foreign_key :mcp_servers, :users, column: :created_by_id, on_delete: :nullify
    add_index :mcp_servers, :created_by_id
    add_index :mcp_servers, :scope_id, name: "index_mcp_servers_awaiting_review",
                                       where: "reviewed_at IS NULL AND rejected_at IS NULL AND archived_at IS NULL"
    add_check_constraint :mcp_servers, "origin IN ('web', 'builder', 'mcp')", name: "mcp_servers_origin"
    add_check_constraint :mcp_servers, "NOT enabled OR reviewed_at IS NOT NULL", name: "mcp_servers_enabled_requires_review"
    add_check_constraint :mcp_servers, "rejected_at IS NULL OR (NOT enabled AND reviewed_at IS NULL)",
                         name: "mcp_servers_rejected_never_enabled"
  end

  def down
    remove_check_constraint :mcp_servers, name: "mcp_servers_rejected_never_enabled"
    remove_check_constraint :mcp_servers, name: "mcp_servers_enabled_requires_review"
    remove_check_constraint :mcp_servers, name: "mcp_servers_origin"
    remove_index :mcp_servers, name: "index_mcp_servers_awaiting_review"
    remove_index :mcp_servers, :created_by_id
    remove_foreign_key :mcp_servers, column: :created_by_id
    remove_column :mcp_servers, :rejected_by_id
    remove_column :mcp_servers, :rejected_at
    remove_column :mcp_servers, :reviewed_at
    remove_column :mcp_servers, :reviewed_by_id
    remove_column :mcp_servers, :origin_session_id
    remove_column :mcp_servers, :created_by_id
    remove_column :mcp_servers, :origin
  end
end
