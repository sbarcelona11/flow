# frozen_string_literal: true

class AllowPrivatePackageInstalls < ActiveRecord::Migration[8.1]
  def change
    change_column_null :template_installs, :commit_sha, true
    add_check_constraint :template_installs, "commit_sha IS NOT NULL OR package_version_id IS NOT NULL",
                         name: "template_installs_source"
  end
end
