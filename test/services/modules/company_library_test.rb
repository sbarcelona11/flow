# frozen_string_literal: true

require "test_helper"

module Modules
  class CompanyLibraryTest < ActiveSupport::TestCase
    include CompositeHelper

    setup { build_composite_project }

    def entries(**options) = CompanyLibrary.new(project: @project, user: @user, **options).call.entries

    test "lists the blocks of the company's newest installable module and api packages" do
      company_package("crm", version: 1)
      newest = company_package("crm", version: 2, label: "Lookup v2")
      record_version(Templates::Package.new(definition: { "format_version" => 1, "namespace" => @company.slug, "slug" => "flow",
                                                         "version" => 1, "name" => "Flow", "workflows" => [ { "key" => "w" } ] }), company: @company)
      entry = entries.sole
      assert_equal [ "#{@company.slug}/lookup@1", "Lookup v2", newest.id, "available" ],
                   [ entry.key, entry.manifest.label, entry.package_version.id, entry.state ]
    end

    test "held, rejected, revoked and withdrawn versions are never listed, and update available looks only at the newest installable" do
      first = company_package("crm", version: 1)
      install!(first)
      company_package("crm", version: 2).revoke!(kind: "revoked", reason: "bad", by: @user)
      company_package("crm", version: 3).revoke!(kind: "withdrawn", reason: "old", by: @user)
      company_package("crm", version: 4).update!(review_state: "held")
      company_package("crm", version: 5).update!(review_state: "rejected")
      assert_equal [ first.id, "installed", 1 ], entries.sole.then { |e| [ e.package_version.id, e.state, e.installed_version ] }

      company_package("crm", version: 6)
      assert_equal [ "update_available", 6 ], entries.sole.then { |e| [ e.state, e.package_version.version ] }
    end

    test "another company's packages are never listed" do
      other = create(:company)
      record_version(api_package("crm", namespace: other.slug, modules: { "modules/block/lookup@1.json" => block_manifest(other.slug, "lookup", connection: "Crm API", operation: "list_items") }), company: other)
      assert_empty entries
    end

    test "a package published from this project is listed but not offered to it" do
      version = company_package("crm", version: 1)
      version.update_columns(source_project_id: @project.id)
      entry = entries.sole
      assert_equal [ false, "This block was published from this project." ], [ entry.available, entry.unavailable_reason ]
    end

    test "a person who can't add resources to the project sees the entry without an install" do
      company_package("crm", version: 1)
      viewer = create(:user, :viewer, :onboarding_completed, company: @company)
      @project.add_collaborator(viewer)
      entry = CompanyLibrary.new(project: @project, user: viewer).call.entries.sole
      assert_equal [ false, "You can't add resources to this project." ], [ entry.available, entry.unavailable_reason ]
    end

    test "used by counts the company projects that installed the package" do
      version = company_package("crm", version: 1)
      2.times { install!(version, project: create(:project, company: @company, owner: @user)) }
      assert_equal 2, entries.sole.used_by
    end

    test "the list stops at the limit and says it was truncated" do
      company_package("crm", version: 1)
      company_package("erp", version: 1)
      result = CompanyLibrary.new(project: @project, user: @user, limit: 1).call
      assert_equal [ 1, true ], [ result.entries.size, result.truncated ]
    end
  end
end
