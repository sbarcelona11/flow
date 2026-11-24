# frozen_string_literal: true

class RenamePackageVersionReviewColumns < ActiveRecord::Migration[8.1]
  def change
    rename_column :package_versions, :reviewed_by_id, :decided_by_id
    rename_column :package_versions, :reviewed_at, :decided_at
  end
end
