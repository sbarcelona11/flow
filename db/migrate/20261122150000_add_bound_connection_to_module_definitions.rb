# frozen_string_literal: true

class AddBoundConnectionToModuleDefinitions < ActiveRecord::Migration[8.1]
  def change
    add_column :module_definitions, :bound_connection_type, :string
    add_column :module_definitions, :bound_connection_id, :bigint
    add_index :module_definitions, %i[bound_connection_type bound_connection_id], name: "index_module_definitions_on_bound_connection"
    add_check_constraint :module_definitions,
                         "(bound_connection_type IS NULL) = (bound_connection_id IS NULL) AND " \
                         "(bound_connection_type IS NULL OR bound_connection_type IN ('ApiConnector', 'MCPServer'))",
                         name: "module_definitions_bound_connection"
  end
end
