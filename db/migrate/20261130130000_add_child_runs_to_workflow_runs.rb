# frozen_string_literal: true

class AddChildRunsToWorkflowRuns < ActiveRecord::Migration[8.1]
  def change
    add_reference :workflow_runs, :parent_step_run, foreign_key: { to_table: :step_runs, on_delete: :nullify }, index: true
    add_reference :workflow_runs, :root_run, foreign_key: false, index: true
    add_column :workflow_runs, :item_index, :integer
    add_column :workflow_runs, :item_key, :string
    add_index :workflow_runs, %i[parent_step_run_id item_index], unique: true, where: "parent_step_run_id IS NOT NULL",
                                                                 name: "index_workflow_runs_on_parent_step_run_and_item_index"
  end
end
