# frozen_string_literal: true

class CreateActionJobs < ActiveRecord::Migration[8.1]
  def change
    create_table :action_jobs do |t|
      t.references :step_run, null: false, foreign_key: { on_delete: :cascade }
      t.references :project, null: false, foreign_key: { on_delete: :cascade }
      t.bigint :company_id, null: false
      t.references :action_call, foreign_key: { on_delete: :nullify }
      t.string :target_type, null: false
      t.jsonb :kind_config, null: false, default: {}
      t.bigint :depends_on_step_ids, array: true, null: false, default: []
      t.string :rate_limit_key
      t.string :handle
      t.string :state, null: false, default: "queued"
      t.datetime :deadline_at, null: false
      t.datetime :submitted_at
      t.datetime :provider_done_at
      t.datetime :fetch_enqueued_at
      t.datetime :last_polled_at
      t.integer :polls, null: false, default: 0
      t.integer :consecutive_poll_errors, null: false, default: 0
      t.jsonb :result
      t.references :workflow_run_asset, foreign_key: { on_delete: :nullify }
      t.text :error
      t.boolean :outcome_unknown, null: false, default: false
      t.timestamps
    end

    add_check_constraint :action_jobs, "state IN ('queued','processing','completed','failed','timed_out')",
                         name: "action_jobs_state_valid"
    add_index :action_jobs, :step_run_id, unique: true, where: "state IN ('queued','processing')",
                                          name: "index_action_jobs_on_step_run_id_open"
    add_index :action_jobs, %i[rate_limit_key state]
    add_index :action_jobs, :company_id
  end
end
