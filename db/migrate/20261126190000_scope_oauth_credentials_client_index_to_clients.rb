# frozen_string_literal: true

class ScopeOauthCredentialsClientIndexToClients < ActiveRecord::Migration[8.1]
  def change
    remove_index :oauth_credentials, %i[owner_type owner_id oauth_client_id provider mcp_server_id],
                 unique: true, nulls_not_distinct: true, name: "idx_oauth_credentials_unique_owner_client"
    add_index :oauth_credentials, %i[owner_type owner_id oauth_client_id provider mcp_server_id],
              unique: true, nulls_not_distinct: true, where: "api_connector_id IS NULL",
              name: "idx_oauth_credentials_unique_owner_client"

    # Rolled back first: the statements above are undone in reverse order.
    # Two connector credentials of one project would break the unrestricted unique index restored on the way down.
    reversible do |dir|
      dir.down { execute "DELETE FROM oauth_credentials WHERE api_connector_id IS NOT NULL" }
    end
  end
end
