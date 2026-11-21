# frozen_string_literal: true

require "test_helper"

# Tests load db/schema.rb, so a migration whose class name does not match its file only fails at deploy time.
class MigrationClassNamesTest < ActiveSupport::TestCase
  test "every migration defines the class its file name inflects to" do
    mismatched = Dir[Rails.root.join("db/migrate/*.rb")].filter_map do |path|
      name = File.basename(path).match(ActiveRecord::Migration::MigrationFilenameRegexp)[2].camelize
      File.basename(path) unless File.read(path).match?(/^class #{name} </)
    end

    assert_empty mismatched
  end
end
