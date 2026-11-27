# frozen_string_literal: true

require "test_helper"

class Packages::BlockSharingTest < ActiveSupport::TestCase
  include CompositeHelper

  setup do
    build_composite_project
    resolve_hosts_publicly!
    @block = create(:module_definition, scope: @project, kind: "block", namespace: "local", slug: "get-invoice", version: 1,
                                        bound_connection: @connector, manifest: block_manifest("local", "get-invoice", connection: "billing", operation: "get_invoice"))
  end

  def sharing(definition = @block, user: @user) = Packages::BlockSharing.for(definition: definition, user: user)

  def shared_package(version:, block_version: 1, source_project: @project)
    manifest = block_manifest(@company.slug, "get-invoice", connection: "Billing API", operation: "list_items", version: block_version)
    record_version(api_package("billing", namespace: @company.slug, version: version, modules: { "modules/block/get-invoice@#{block_version}.json" => manifest }),
                   company: @company, source_project: source_project)
  end

  test "a block made here and never shared is shareable with its connector preselected" do
    result = sharing
    assert_equal [ true, nil, nil, [ @connector.id ] ], result.values_at(:shareable, :reason, :package, :connector_ids)
  end

  test "a block not enabled is not shareable, with a reason" do
    @block.update_columns(enabled: false)
    assert_equal [ false, "Review and enable the block before sharing it." ], sharing.values_at(:shareable, :reason)
  end

  test "a block that came from a package is not shareable, with a reason" do
    install = install!(company_package("crm", version: 1))
    @block.update_columns(template_install_id: install.id)
    assert_equal [ false, "Only a block made in this project can be shared." ], sharing.values_at(:shareable, :reason)
  end

  test "a composite preselects no connector" do
    @block.update_columns(bound_connection_id: nil, bound_connection_type: nil)
    assert_equal [], sharing[:connector_ids]
  end

  test "after publishing it reads as shared, and a later block version is not shared yet" do
    shared_package(version: 2)
    result = sharing
    assert_equal [ "#{@company.slug}/billing@2", 2, true ], [ result[:package][:ref], result[:package][:latest_version], result[:shared_this_version] ]
    newer = create(:module_definition, scope: @project, kind: "block", namespace: "local", slug: "get-invoice", version: 2,
                                       bound_connection: @connector, manifest: @block.manifest.merge("version" => 2))
    assert_equal false, sharing(newer)[:shared_this_version] # rubocop:disable Minitest/RefuteFalse
  end

  test "a package published from another project does not count as shared here" do
    shared_package(version: 1, source_project: create(:project, company: @company, owner: @user))
    assert_nil sharing[:package]
  end

  test "used by counts every live install in the company and names only the projects the viewer can open" do
    version = shared_package(version: 1)
    open_project = create(:project, company: @company, owner: @user)
    hidden_project = create(:project, company: @company, owner: create(:user, :admin, company: @company))
    archived = create(:project, company: @company, owner: @user, state: "archived")
    [ open_project, hidden_project, archived ].each { |project| install!(version, project: project) }
    member = create(:user, :employee, :onboarding_completed, company: @company)
    @project.add_collaborator(member)
    open_project.add_collaborator(member)
    assert_equal [ 2, [ open_project.name ] ], sharing(user: member).values_at(:used_by_count, :used_by)
  end

  test "another company's installs are never counted" do
    shared_package(version: 1)
    other = create(:company)
    theirs = record_version(api_package("billing", namespace: @company.slug), company: other)
    install!(theirs, project: create(:project, company: other, owner: create(:user, :admin, company: other)))
    assert_equal 0, sharing[:used_by_count]
  end

  test "a package holding two versions of the slug reads as shared for the version that is in it" do
    older = block_manifest(@company.slug, "get-invoice", connection: "Billing API", operation: "list_items", version: 1)
    newer = block_manifest(@company.slug, "get-invoice", connection: "Billing API", operation: "list_items", version: 2)
    record_version(api_package("billing", namespace: @company.slug, version: 1, modules: { "modules/a.json" => older, "modules/b.json" => newer }),
                   company: @company, source_project: @project)
    later = create(:module_definition, scope: @project, kind: "block", namespace: "local", slug: "get-invoice", version: 2,
                                       bound_connection: @connector, manifest: @block.manifest.merge("version" => 2))
    assert_equal [ true, true ], [ sharing[:shared_this_version], sharing(later)[:shared_this_version] ]
  end

  test "a package shared long ago is still found among many later packages of the project" do
    shared_package(version: 1)
    250.times do |index|
      record_version(api_package("other-#{index}", namespace: @company.slug, version: 1, modules: {}), company: @company, source_project: @project)
    end
    assert_equal "#{@company.slug}/billing@1", sharing[:package][:ref]
  end

  test "a revoked block says so and keeps where it was shared" do
    shared_package(version: 1)
    @block.update_columns(package_revoked_at: Time.current, enabled: false)
    result = sharing
    assert_equal false, result[:shareable] # rubocop:disable Minitest/RefuteFalse
    assert_equal "This block was revoked by its publisher, so it can't be shared again.", result[:reason]
    assert_equal "#{@company.slug}/billing@1", result[:package][:ref]
  end

  test "a shared block names what the package's newest version holds, so the next version can keep it" do
    get_invoice = block_manifest(@company.slug, "get-invoice", connection: "Billing API", operation: "list_items")
    list_invoices = block_manifest(@company.slug, "list-invoices", connection: "Billing API", operation: "list_items")
    record_version(api_package("billing", namespace: @company.slug, version: 1,
                                          modules: { "modules/block/get-invoice@1.json" => get_invoice, "modules/block/list-invoices@1.json" => list_invoices },
                                          extra: { "workflows" => [ { "key" => "monthly", "name" => "Monthly invoices", "steps" => [] } ] }),
                   company: @company, source_project: @project)

    assert_equal({ blocks: [ "#{@company.slug}/get-invoice@1", "#{@company.slug}/list-invoices@1" ], connectors: [ "Billing API" ],
                   workflows: [ "Monthly invoices" ] }, sharing[:package][:contents])
  end

  test "an admin sees the names of every project that uses it" do
    version = shared_package(version: 1)
    other = create(:project, company: @company, owner: create(:user, :admin, company: @company))
    install!(version, project: other)
    assert_equal [ 1, [ other.name ] ], sharing.values_at(:used_by_count, :used_by)
  end
end
