# frozen_string_literal: true

class ScopeOauthCredentialsClientIndexToClients < ActiveRecord::Migration[8.1]
  def change
    remove_index :oauth_credentials, %i[owner_type owner_id oauth_client_id provider mcp_server_id],
                 unique: true, nulls_not_distinct: true, name: "idx_oauth_credentials_unique_owner_client"
    add_index :oauth_credentials, %i[owner_type owner_id oauth_client_id provider mcp_server_id],
              unique: true, nulls_not_distinct: true, where: "api_connector_id IS NULL",
              name: "idx_oauth_credentials_unique_owner_client"
  end
end
