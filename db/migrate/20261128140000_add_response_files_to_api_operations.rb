# frozen_string_literal: true

class AddResponseFilesToApiOperations < ActiveRecord::Migration[8.1]
  def change
    add_column :api_operations, :response_files, :jsonb
  end
end
