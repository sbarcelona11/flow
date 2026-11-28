# frozen_string_literal: true

class AddPortBindingsToSteps < ActiveRecord::Migration[8.1]
  def change
    add_column :steps, :port_bindings, :jsonb
  end
end
