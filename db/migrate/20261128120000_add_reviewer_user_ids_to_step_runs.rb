# frozen_string_literal: true

class AddReviewerUserIdsToStepRuns < ActiveRecord::Migration[8.1]
  def change
    add_column :step_runs, :reviewer_user_ids, :jsonb
  end
end
