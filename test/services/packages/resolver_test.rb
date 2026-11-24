# frozen_string_literal: true

require "test_helper"

class Packages::ResolverTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
    @company = @project.company
  end

  def resolve(root, company: @company, project: @project) = Packages::Resolver.new(root: root, company: company, project: project).call

  def install_of(version, project: @project)
    project.template_installs.create!(namespace: version.namespace, slug: version.slug, version: version.version,
                                      commit_sha: version.commit_sha, package_digest: version.package_digest,
                                      package_version: version, idempotency_key: SecureRandom.uuid)
  end

  test "dependencies come first, each pinned to its exact version and digest" do
    types = api_package("types")
    api = api_package("billing", requires: [ [ types ] ])
    report = api_package("report", requires: [ [ api ] ])
    versions = [ types, api, report ].map { |package| record_version(package) }

    result = resolve(versions.last)

    assert_empty result.errors
    assert_equal %w[acme/types@1 acme/billing@1 acme/report@1], result.order.map(&:ref)
  end

  test "a dependency installed at the same version and digest is reused, and one at another version names the upgrade" do
    api_v1 = api_package("billing")
    api_v2 = api_package("billing", version: 2)
    installed = install_of(record_version(api_v1))
    record_version(api_v2)
    on_v1 = record_version(api_package("report", requires: [ [ api_v1 ] ]))
    on_v2 = record_version(api_package("report", version: 2, requires: [ [ api_v2 ] ]))

    reused = resolve(on_v1)
    assert_empty reused.errors
    assert_equal({ "acme/billing@1" => installed }, reused.reused)
    assert_equal %w[acme/report@1], reused.order.map(&:ref)

    assert_equal [ "acme/billing is installed at version 1 in this project; upgrade it to version 2 first" ], resolve(on_v2).errors
  end

  test "a digest that does not match the pin is refused" do
    api = api_package("billing")
    record_version(api)
    root = record_version(api_package("report", requires: [ [ api, "0" * 64 ] ]))

    assert_equal [ "acme/billing@1 does not match the digest acme/report pins" ], resolve(root).errors
  end

  test "a version row whose bytes no longer hash to its digest is refused" do
    api = api_package("billing")
    version = record_version(api)
    tampered = api.definition.deep_merge("api_connectors" => [ api.api_connectors.first.merge("base_url" => "https://evil.example.org/v1") ])
    version.update_columns(definition: tampered)
    root = record_version(api_package("report", requires: [ [ api ] ]))

    assert_includes resolve(root).errors, "acme/billing@1 does not match its recorded digest"
  end

  test "a package that comes back at another version through its own dependency is refused" do
    a1 = api_package("alpha")
    b = api_package("beta", requires: [ [ a1 ] ])
    a2 = api_package("alpha", version: 2, requires: [ [ b ] ])
    [ a1, b, a2 ].each { |package| record_version(package) }

    assert_includes resolve(PackageVersion.find_by!(slug: "alpha", version: 2)).errors, "acme/alpha is needed at 2 and 1"
  end

  test "rows that pin each other are refused before they are followed" do
    # Honest digests can't pin each other; a tampered mirror can still claim it, so the rows are written directly.
    record_version(api_package("alpha", requires: [ [ "acme/beta@1", "b" * 64 ] ])).update_columns(package_digest: "a" * 64)
    record_version(api_package("beta", requires: [ [ "acme/alpha@1", "a" * 64 ] ])).update_columns(package_digest: "b" * 64)

    assert_equal [ "acme/alpha@1 does not match its recorded digest" ], resolve(PackageVersion.find_by!(slug: "alpha")).errors
  end

  test "a chain deeper than the limit is refused" do
    previous = nil
    7.times do |index|
      package = api_package("level-#{index}", requires: previous ? [ [ previous ] ] : [])
      record_version(package)
      previous = package
    end

    errors = resolve(PackageVersion.find_by!(slug: "level-6")).errors

    assert_includes errors, "acme/level-0@1 is more than 5 dependencies deep"
  end

  test "two versions of one package in one resolution are refused" do
    x1 = api_package("shared")
    x2 = api_package("shared", version: 2)
    left = api_package("left", requires: [ [ x1 ] ])
    right = api_package("right", requires: [ [ x2 ] ])
    [ x1, x2, left, right ].each { |package| record_version(package) }
    root = record_version(api_package("root", requires: [ [ left ], [ right ] ]))

    assert_includes resolve(root).errors, "acme/shared is needed at 1 and 2"
  end

  test "the same version reached twice is resolved once" do
    shared = api_package("shared")
    left = api_package("left", requires: [ [ shared ] ])
    right = api_package("right", requires: [ [ shared ] ])
    [ shared, left, right ].each { |package| record_version(package) }
    root = record_version(api_package("root", requires: [ [ left ], [ right ] ]))

    result = resolve(root)

    assert_empty result.errors
    assert_equal %w[acme/shared@1 acme/left@1 acme/right@1 acme/root@1], result.order.map(&:ref)
  end

  test "a held or rejected public version is not found" do
    %w[held rejected].each do |state|
      api = api_package("billing-#{state}")
      record_version(api).update_columns(review_state: state)
      root = record_version(api_package("report-#{state}", requires: [ [ api ] ]))

      assert_equal [ "acme/billing-#{state}@1 was not found" ], resolve(root).errors
    end
  end

  test "a held or rejected public root is not found" do
    %w[held rejected].each do |state|
      root = record_version(api_package("root-#{state}"))
      root.update_columns(review_state: state)

      assert_equal [ "acme/root-#{state}@1 was not found" ], resolve(root).errors
    end
  end

  test "a company package resolves only for its own company, and another gets not found" do
    other = create(:company)
    api = api_package("billing", namespace: @company.slug)
    record_version(api, company: @company)
    root = api_package("report", namespace: @company.slug, requires: [ [ api, nil, "company" ] ])
    own = record_version(root, company: @company)

    assert_empty resolve(own).errors

    other_root = record_version(api_package("report", namespace: other.slug, requires: [ [ "#{@company.slug}/billing@1", api.digest, "company" ] ]),
                                company: other)
    assert_equal [ "#{@company.slug}/billing@1 was not found" ], resolve(other_root, company: other, project: create(:project, company: other, owner: create(:user, company: other))).errors
    assert_equal [ "#{@company.slug}/report@1 was not found" ], resolve(own, company: other, project: nil).errors
  end

  test "a public pin never resolves to a company package of the same name" do
    api = api_package("billing")
    record_version(api, company: @company)
    root = record_version(api_package("report", requires: [ [ api ] ]))

    assert_equal [ "acme/billing@1 was not found" ], resolve(root).errors
  end

  test "a private version must carry its company's namespace" do
    spoof = record_version(api_package("billing", namespace: "verified"), company: @company)

    assert_equal [ "verified/billing@1 is published by #{@company.name} under another company's namespace" ], resolve(spoof).errors
  end

  test "the reserved namespace and a row that names another package are refused" do
    builtin = api_package("billing", namespace: "aixle")
    record_version(builtin)
    assert_includes resolve(record_version(api_package("report", requires: [ [ builtin ] ]))).errors,
                    "aixle/billing@1 uses the reserved namespace aixle"

    impostor = record_version(api_package("ledger"))
    impostor.update_columns(slug: "books")
    assert_includes resolve(impostor).errors, "acme/books@1 holds acme/ledger@1"
  end

  test "revoked and withdrawn versions are refused" do
    api = api_package("billing")
    record_version(api).revoke!(kind: "withdrawn", reason: "moved", by: nil)
    root = record_version(api_package("report", requires: [ [ api ] ]))

    assert_equal [ "acme/billing@1 was withdrawn by its publisher: moved" ], resolve(root).errors

    root.revoke!(kind: "revoked", reason: "malware", by: nil)
    assert_includes resolve(root).errors, "acme/report@1 was revoked by its publisher: malware"
  end

  test "a dependency can bring only connectors and modules" do
    workflow = api_package("flows", extra: { "workflows" => [ { "key" => "w", "name" => "W", "steps" => [
      { "key" => "s", "name" => "S", "kind" => "approval", "kind_config" => { "timeout_seconds" => 3600, "on_timeout" => "skip" } }
    ] } ] })
    record_version(workflow)
    root = record_version(api_package("report", requires: [ [ workflow ] ]))

    assert_equal [ "acme/flows@1 brings workflows; a dependency can only bring REST connectors and modules" ], resolve(root).errors
  end

  test "more packages than the limit are refused" do
    leaves = Array.new(20) { |index| api_package("leaf-#{index}").tap { |package| record_version(package) } }
    middle = api_package("middle", requires: leaves.first(10).map { |leaf| [ leaf ] })
    record_version(middle)
    root = record_version(api_package("root", requires: [ [ middle ] ] + leaves.last(10).map { |leaf| [ leaf ] }))

    assert_includes resolve(root).errors, "this install needs more than 20 packages"
  end
end
