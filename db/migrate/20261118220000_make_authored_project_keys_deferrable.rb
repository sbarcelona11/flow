# frozen_string_literal: true

class MakeAuthoredProjectKeysDeferrable < ActiveRecord::Migration[8.1]
  TABLES = %w[api_connectors module_definitions].freeze

  # A project move changes the project's company and these rows' company in one transaction; the composite key can
  # only follow when it is checked at commit (ProjectMove::Mover defers it).
  def up
    TABLES.each { |table| execute "ALTER TABLE #{table} ALTER CONSTRAINT fk_#{table}_project_company DEFERRABLE INITIALLY IMMEDIATE" }
  end

  def down
    TABLES.each { |table| execute "ALTER TABLE #{table} ALTER CONSTRAINT fk_#{table}_project_company NOT DEFERRABLE" }
  end
end
