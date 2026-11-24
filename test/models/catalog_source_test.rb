# frozen_string_literal: true

require "test_helper"

class CatalogSourceTest < ActiveSupport::TestCase
  def source(**attrs) = CatalogSource.new({ namespace: "acme", repository: "acme-corp/flow-pack" }.merge(attrs))

  test "a namespace and a repository make a valid source with safe defaults" do
    record = source

    assert_predicate record, :valid?
    assert_equal [ "main", "active", true, false ], [ record.branch, record.status, record.review_required, record.verified ]
    assert_predicate record, :active?
  end

  test "the repository must be owner/name and nothing else" do
    [ "https://github.com/acme-corp/flow-pack", "acme-corp", "acme-corp/..", "../flow-pack", "-acme/flow-pack", "acme corp/flow", "a/b/c" ].each do |bad|
      assert_not source(repository: bad).valid?, "#{bad} should be refused"
    end
    assert_predicate source(repository: "Acme-Corp/flow.pack_1"), :valid?
  end

  test "the namespace follows the package name format and is unique" do
    assert_not source(namespace: "Not Valid").valid?
    create(:catalog_source, namespace: "acme")
    assert_not source.valid?
  end

  test "a namespace already used by the built-in catalog is refused when the source is created" do
    create(:package_version, namespace: "acme")
    assert_not source.valid?

    CatalogNamespace.create!(name: "other", display_name: "Other", synced_at: Time.current)
    assert_not source(namespace: "other").valid?
  end

  test "a namespace equal to a company slug or holding a company's private versions is refused" do
    company = create(:company)
    assert_not source(namespace: company.slug).valid?

    create(:package_version, :company, namespace: "private-ns")
    assert_not source(namespace: "private-ns").valid?
  end

  test "the reserved built-in namespace is refused" do
    assert_not source(namespace: "aixle").valid?
  end

  test "an existing source stays valid once its namespace shows up in the catalog" do
    record = create(:catalog_source, namespace: "acme")
    create(:package_version, namespace: "acme")

    assert_predicate record.reload, :valid?
  end

  test "a suspended source needs a reason" do
    assert_not source(status: "suspended").valid?
    record = source(status: "suspended", suspension_reason: "abuse")

    assert_predicate record, :valid?
    assert_predicate record, :suspended?
    assert_not_includes CatalogSource.active, record
  end

  test "the status is limited to active and suspended" do
    assert_not source(status: "gone").valid?
  end

  test "renaming an unsynced source onto a claimed namespace is refused, onto a free one allowed" do
    record = create(:catalog_source, namespace: "free-one")
    create(:package_version, namespace: "taken")
    CatalogNamespace.create!(name: "claimed", display_name: "Claimed", synced_at: Time.current)

    assert_not record.update(namespace: "taken")
    assert_not record.update(namespace: "claimed")
    assert_predicate record.reload, :valid?
    assert record.update(namespace: "free-two")
  end

  test "a synced source whose namespace rows exist can still update other fields" do
    record = create(:catalog_source, namespace: "acme")
    create(:package_version, namespace: "acme")
    CatalogNamespace.create!(name: "acme", display_name: "Acme", synced_at: Time.current)

    assert record.update(display_name: "Acme Corp", branch: "dev")
  end

  test "the url must be http(s) when present" do
    assert_predicate source(url: ""), :valid?
    assert_predicate source(url: "https://acme.example/x"), :valid?
    [ "javascript:alert(1)", "ftp://acme.example", "not a url", "https://" ].each do |bad|
      assert_not source(url: bad).valid?, "#{bad} should be refused"
    end
  end
end
