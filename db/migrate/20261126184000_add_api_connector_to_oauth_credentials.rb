# frozen_string_literal: true

class AddApiConnectorToOauthCredentials < ActiveRecord::Migration[8.1]
  def change
    add_reference :oauth_credentials, :api_connector, foreign_key: { on_delete: :cascade }, index: true
    add_column :oauth_credentials, :grant_type, :string
    change_column_null :oauth_credentials, :oauth_client_id, true

    add_index :oauth_credentials, %i[owner_type owner_id api_connector_id], unique: true,
              where: "api_connector_id IS NOT NULL", name: "idx_oauth_credentials_unique_owner_connector"
    add_check_constraint :oauth_credentials, "num_nonnulls(mcp_server_id, api_connector_id) <= 1",
                         name: "oauth_credentials_one_resource"
    add_check_constraint :oauth_credentials, "oauth_client_id IS NOT NULL OR api_connector_id IS NOT NULL",
                         name: "oauth_credentials_client_or_connector"

    # Rolled back first: the statements above are undone in reverse order.
    # Connector credentials have no OAuth client, so the NOT NULL cannot come back while they exist.
    reversible do |dir|
      dir.down { execute "DELETE FROM oauth_credentials WHERE api_connector_id IS NOT NULL" }
    end
  end
end
