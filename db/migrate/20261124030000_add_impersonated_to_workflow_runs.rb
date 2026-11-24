# frozen_string_literal: true

class AddImpersonatedToWorkflowRuns < ActiveRecord::Migration[8.1]
  def change
    add_column :workflow_runs, :impersonated, :boolean, default: false, null: false
  end
end
