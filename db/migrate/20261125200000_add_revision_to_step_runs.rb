# frozen_string_literal: true

class AddRevisionToStepRuns < ActiveRecord::Migration[8.1]
  def change
    add_column :step_runs, :decision, :string
    add_column :step_runs, :revision_instruction, :text
    add_reference :step_runs, :revision_of_step_run, foreign_key: { to_table: :step_runs, on_delete: :nullify }, index: true
  end
end
