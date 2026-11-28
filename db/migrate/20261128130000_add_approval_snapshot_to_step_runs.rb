# frozen_string_literal: true

class AddApprovalSnapshotToStepRuns < ActiveRecord::Migration[8.1]
  def change
    add_column :step_runs, :approval_snapshot, :jsonb
  end
end
