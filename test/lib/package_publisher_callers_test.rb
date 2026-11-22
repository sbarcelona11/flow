# frozen_string_literal: true

require "test_helper"

# Publishing distributes a package to a whole company, so it is the web's alone: no tool, job or service starts one.
class PackagePublisherCallersTest < ActiveSupport::TestCase
  CALL = /\bPackages::Publisher\b|\bPublisher\s*\.\s*publish!|\bPackageVersion\s*\.\s*(?:create!?|new|insert!?|insert_all!?|upsert!?)\b/
  ROOTS = %w[app lib config db].freeze
  ALLOWED = [ "app/controllers/web/company/projects/package_publications_controller.rb", "app/services/packages/publisher.rb" ].freeze

  def offenders(base = Rails.root)
    ROOTS.flat_map { |root| Dir[File.join(base, "#{root}/**/*.{rb,rake,erb}")] }.filter_map do |path|
      relative = Pathname(path).relative_path_from(Pathname(base)).to_s
      next if ALLOWED.include?(relative) || relative.start_with?("db/migrate/", "db/schema.rb")

      relative if File.read(path).match?(CALL)
    end
  end

  test "only the web publish controller starts a publish, and only the publisher creates a version row directly" do
    assert_empty offenders
  end

  test "a tool that reaches the publisher is reported" do
    Dir.mktmpdir do |base|
      FileUtils.mkdir_p(File.join(base, "app/services/personal_tools"))
      File.write(File.join(base, "app/services/personal_tools/tool.rb"), "Packages::Publisher.publish!(project: p, user_session: s)\n")
      File.write(File.join(base, "app/services/fine.rb"), "PackageVersion.for_company(c).to_a\n")

      assert_equal [ "app/services/personal_tools/tool.rb" ], offenders(base)
    end
  end
end
