# frozen_string_literal: true

class AddLoopItemsToStepRuns < ActiveRecord::Migration[8.1]
  def change
    add_column :step_runs, :loop_items, :jsonb
  end
end
