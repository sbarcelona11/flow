# frozen_string_literal: true

class AddReviewStateIndexToPackageVersions < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :package_versions, :review_state, algorithm: :concurrently, if_not_exists: true
  end
end
