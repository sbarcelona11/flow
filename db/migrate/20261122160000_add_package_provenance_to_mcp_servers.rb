# frozen_string_literal: true

class AddPackageProvenanceToMCPServers < ActiveRecord::Migration[8.1]
  def change
    add_reference :mcp_servers, :template_install, foreign_key: { on_delete: :nullify }
    add_column :mcp_servers, :package_revoked_at, :datetime
    add_check_constraint :mcp_servers, "NOT enabled OR package_revoked_at IS NULL", name: "mcp_servers_package_revoked_disabled"
  end
end
