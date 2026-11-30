# frozen_string_literal: true

class AddProvenanceToWorkflowRunAssets < ActiveRecord::Migration[8.1]
  def change
    add_column :workflow_run_assets, :provenance, :jsonb
  end
end
