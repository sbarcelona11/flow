# frozen_string_literal: true

class AddUnitCosts < ActiveRecord::Migration[8.1]
  def change
    add_column :api_operations, :unit_cost_cents, :integer
    add_column :api_operations, :quantity_path, :string
    add_column :action_calls, :reported_cost_cents, :integer
  end
end
