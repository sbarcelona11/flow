# frozen_string_literal: true

class AddEditTrailToWorkflowRunAssets < ActiveRecord::Migration[8.1]
  def change
    add_reference :workflow_run_assets, :edited_by, foreign_key: { to_table: :users, on_delete: :nullify }, index: false
    add_column :workflow_run_assets, :edited_at, :datetime
    add_reference :workflow_run_assets, :supersedes, foreign_key: { to_table: :workflow_run_assets, on_delete: :nullify }, index: true
  end
end
