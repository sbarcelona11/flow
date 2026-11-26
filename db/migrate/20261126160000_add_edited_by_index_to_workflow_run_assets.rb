# frozen_string_literal: true

class AddEditedByIndexToWorkflowRunAssets < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :workflow_run_assets, :edited_by_id, where: "edited_by_id IS NOT NULL",
              algorithm: :concurrently, if_not_exists: true
  end
end
