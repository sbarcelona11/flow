# frozen_string_literal: true

class AddBranchesToStepsAndRuns < ActiveRecord::Migration[8.1]
  def change
    add_column :steps, :branch_dependencies, :jsonb
    add_column :step_runs, :branch_verdict, :string
    add_column :workflow_runs, :step_graph, :jsonb
  end
end
