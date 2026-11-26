# frozen_string_literal: true

class AddPaginationConfigToApiOperations < ActiveRecord::Migration[8.1]
  def change
    add_column :api_operations, :pagination_config, :jsonb
  end
end
