# frozen_string_literal: true

class AddAsyncConfigToApiOperations < ActiveRecord::Migration[8.1]
  def change
    add_column :api_operations, :async_config, :jsonb
  end
end
