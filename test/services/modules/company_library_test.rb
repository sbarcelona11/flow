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

    test "a block that is not an action or composite is listed but not offered" do
      manifest = block_manifest(@company.slug, "agentic", connection: "Crm API", operation: "list_items").merge("executor" => "control", "control" => "approval").except("uses", "effect")
      record_version(api_package("crm", namespace: @company.slug, modules: { "modules/block/agentic@1.json" => manifest }), company: @company)
      entry = entries.sole
      assert_equal [ false, "Only action and composite blocks can be added as steps." ], [ entry.available, entry.unavailable_reason ]
    end

    test "a module package is listed" do
      manifest = block_manifest(@company.slug, "lookup", connection: "Crm API", operation: "list_items")
      definition = { "format_version" => 1, "namespace" => @company.slug, "slug" => "mods", "version" => 1, "name" => "Mods",
                     "modules" => [ { "kind" => "block", "ref" => "#{@company.slug}/lookup@1", "path" => "modules/block/lookup@1.json",
                                      "sha256" => Digest::SHA256.hexdigest(JSON.generate(manifest)) } ] }
      package = Templates::Package.new(definition: definition, files: { "modules/block/lookup@1.json" => JSON.generate(manifest) })
      assert_equal "module", package.kind
      record_version(package, company: @company)
      assert_equal [ "#{@company.slug}/lookup@1" ], entries.map(&:key)
    end

    test "uninstalled installs count for neither state nor used by" do
      version = company_package("crm", version: 1)
      install!(version).update!(uninstalled_at: Time.current)
      install!(version, project: create(:project, company: @company, owner: @user)).update!(uninstalled_at: Time.current)
      entry = entries.sole
      assert_equal [ "available", nil, 0 ], [ entry.state, entry.install_id, entry.used_by ]
    end

    test "archived projects are not counted in used by" do
      version = company_package("crm", version: 1)
      install!(version, project: create(:project, company: @company, owner: @user))
      install!(version, project: create(:project, company: @company, owner: @user, state: :archived))
      assert_equal 1, entries.sole.used_by
    end

    test "an install of a revoked version reads as revoked, not installed" do
      version = company_package("crm", version: 1)
      install!(version)
      company_package("crm", version: 2)
      version.revoke!(kind: "revoked", reason: "bad", by: @user)
      assert_equal [ "revoked", 1, 2 ], entries.sole.then { |e| [ e.state, e.installed_version, e.package_version.version ] }
    end

    test "an install of a withdrawn version is still installed" do
      version = company_package("crm", version: 1)
      install!(version)
      version.revoke!(kind: "withdrawn", reason: "old", by: @user)
      company_package("crm", version: 2)
      assert_equal "update_available", entries.sole.state
    end

    test "another company's installs never change the state or the count" do
      version = company_package("crm", version: 1)
      other = create(:company)
      other_project = create(:project, company: other, owner: create(:user, :admin, :onboarding_completed, company: other))
      theirs = record_version(api_package("crm", namespace: other.slug, modules: { "modules/block/lookup@1.json" => block_manifest(other.slug, "lookup", connection: "Crm API", operation: "list_items") }), company: other)
      install!(theirs, project: other_project)
      TemplateInstall.create!(project: other_project, package_version: version, namespace: version.namespace, slug: version.slug, version: 1,
                              package_digest: version.package_digest, idempotency_key: SecureRandom.uuid, installed_by: other_project.owner)
      entry = entries.sole
      assert_equal [ "available", 0 ], [ entry.state, entry.used_by ]
    end

    test "a malformed published package is skipped and logged by ref without hiding the others" do
      broken = company_package("crm", version: 1)
      broken.update_columns(definition: broken.definition.merge("modules" => [ 1, "x" ]))
      company_package("erp", version: 1)
      log = StringIO.new
      previous = Rails.logger
      Rails.logger = Logger.new(log)
      begin
        assert_equal [ "erp" ], entries.map { |entry| entry.package_version.slug }
      ensure
        Rails.logger = previous
      end
      assert_includes log.string, broken.ref
    end

    test "two packages offering the same block key stay two rows, each with its own package" do
      company_package("crm", version: 1)
      company_package("erp", version: 1)
      assert_equal [ [ "#{@company.slug}/lookup@1" ] * 2, [ "#{@company.slug}/crm@1", "#{@company.slug}/erp@1" ] ],
                   [ entries.map(&:key), entries.map { |entry| entry.package_version.ref } ]
    end
  end
end
