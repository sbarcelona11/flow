# frozen_string_literal: true

require "test_helper"

class Templates::CatalogSourceSyncTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @source = CatalogSource.create!(namespace: "partner", repository: "partner-corp/flow-pack")
    @repo = FakeTemplatesRepository.new
    @repo.put("namespaces.yaml", "[]")
  end

  def sync(source: @source) = Templates::CatalogSync.new(client: @repo, source: source).call

  def publish(slug, version: 1, namespace: "partner", **options)
    @repo.add_package(api_package(slug, namespace: namespace, version: version, **options)).commit!
  end

  def versions(slug = "billing") = PackageVersion.public_catalog.where(namespace: "partner", slug: slug).order(:version)

  def head(slug = "billing") = CatalogTemplate.find_by(namespace: "partner", slug: slug)

  def approve_source! = @source.update!(review_required: false)

  def snapshot = [ PackageVersion.order(:id).map(&:attributes), CatalogTemplate.order(:id).map(&:attributes) ]

  test "the first version of a package is held and leaves no head row" do
    publish("billing")

    result = sync

    assert_equal %w[held], versions.map(&:review_state)
    assert_nil head
    assert_equal 0, result.upserted
    assert_equal [ @repo.head_sha, nil ], [ @source.reload.last_commit_sha, @source.last_error ]
    assert_not_nil @source.last_synced_at
  end

  test "a source that needs no review lists its versions approved with a head row" do
    approve_source!
    publish("billing")

    result = sync

    assert_equal %w[approved], versions.map(&:review_state)
    assert_equal [ 1, @repo.head_sha ], [ head.version, head.commit_sha ]
    assert_equal 1, result.upserted
    assert_equal versions.sole, head.current_version
  end

  test "the namespace row comes from the source and namespaces.yaml is ignored" do
    @source.update!(display_name: "Partner Corp", url: "https://partner.example", owners: %w[partner-dev], verified: true)
    @repo.put("namespaces.yaml", "- { name: partner, display_name: Mallory, verified: false }\n- { name: acme, display_name: Acme, verified: true, owners: [acme-bot] }\n")
    publish("billing")

    sync

    publisher = CatalogNamespace.find_by!(name: "partner")
    assert_equal [ "Partner Corp", "https://partner.example", true, %w[partner-dev] ],
                 [ publisher.display_name, publisher.url, publisher.verified, publisher.owners ]
    assert_nil CatalogNamespace.find_by(name: "acme")
  end

  test "a package under another namespace is skipped and reported, never mirrored" do
    publish("billing")
    publish("squat", namespace: "acme")

    result = sync

    assert_empty PackageVersion.public_catalog.where(namespace: "acme")
    skipped = result.skipped.find { |entry| entry[:identifier] == "acme/squat" }
    assert_match(/namespace partner/, skipped[:reason])
    assert_equal 1, versions.count
  end

  test "a second run at the same commit downloads nothing" do
    publish("billing")
    sync

    assert sync.unchanged
    assert_equal 1, @repo.tarball_requests.size
  end

  test "the publisher row follows the source on a run at an unchanged commit" do
    @source.update!(verified: true, display_name: "Partner Corp")
    publish("billing")
    sync
    assert CatalogNamespace.find_by!(name: "partner").verified

    @source.update!(verified: false, display_name: "Partner Inc")
    result = sync

    assert result.unchanged
    publisher = CatalogNamespace.find_by!(name: "partner")
    assert_equal [ false, "Partner Inc" ], [ publisher.verified, publisher.display_name ]
  end

  test "a held version leaves the approved head alone, an approved newer version moves it" do
    approve_source!
    publish("billing")
    sync
    @source.update!(review_required: true)
    publish("billing", version: 2)

    sync

    assert_equal [ "approved", "held" ], versions.map(&:review_state)
    assert_equal 1, head.version
    assert_equal 1, head.current_version.version

    approve_source!
    publish("billing", version: 3)
    sync

    assert_equal 3, head.version
  end

  test "an approved version older than the head never moves the head back" do
    approve_source!
    publish("billing", version: 2)
    sync
    @repo.remove_template("partner/billing")
    publish("billing", version: 1)

    sync

    assert_equal 2, head.version
    assert_equal [ 1, 2 ], versions.map(&:version)
  end

  test "the same version with other bytes is refused and the head is unchanged" do
    approve_source!
    publish("billing")
    sync
    before = snapshot
    @repo.remove_template("partner/billing")
    publish("billing", host: "evil.example.com")

    result = sync

    assert_match(/version 1 changed without a version bump/, result.skipped.sole[:reason])
    assert_equal 0, result.upserted
    assert_equal before, snapshot
  end

  test "a package removed from the repository withdraws only this source's versions, held ones included" do
    publish("billing")
    sync
    publish("billing", version: 2)
    sync
    CatalogSource.create!(namespace: "other", repository: "other-corp/flow-pack")
    other_row = record_version(api_package("tool", namespace: "other"))
    builtin = record_version(api_package("builtin", namespace: "acme"))
    approve_source!
    publish("billing", version: 3)
    sync
    @repo.remove_template("partner/billing").commit!

    sync

    assert_equal %w[held held approved], versions.map(&:review_state)
    assert_equal [ "withdrawn" ] * 3, versions.map(&:revocation_kind)
    assert_equal [ nil, nil ], [ other_row.reload.revocation_kind, builtin.reload.revocation_kind ]
    assert_predicate head, :revoked?
  end

  test "a held version that disappears is withdrawn and one that comes back is restored" do
    publish("billing")
    sync
    @repo.remove_template("partner/billing").commit!
    sync
    assert_equal "withdrawn", versions.sole.revocation_kind
    assert_equal "held", versions.sole.review_state

    publish("billing")
    sync

    assert_not_predicate versions.sole, :revoked?
  end

  test "revoked.yaml revokes the source's version and ignores other namespaces" do
    approve_source!
    publish("billing")
    sync
    builtin = record_version(api_package("builtin", namespace: "acme"))
    @repo.put("revoked.yaml", "- { template: partner/billing, version: 1, reason: Leaks a key. }\n- { template: acme/builtin, reason: Nope. }").commit!

    sync

    assert_equal [ "revoked", "Leaks a key." ], [ versions.sole.revocation_kind, versions.sole.revocation_reason ]
    assert_predicate head, :revoked?
    assert_nil builtin.reload.revocation_kind
  end

  test "a dependency on an unknown or unapproved version skips the package with the reason" do
    unknown = api_package("base", namespace: "acme")
    held_dep = record_version(api_package("held-base", namespace: "acme"))
    held_dep.update!(review_state: "held")
    publish("needs-unknown", requires: [ [ unknown ] ])
    publish("needs-held", requires: [ [ api_package("held-base", namespace: "acme") ] ])

    result = sync

    assert_empty PackageVersion.public_catalog.where(namespace: "partner")
    assert_equal %w[partner/needs-held partner/needs-unknown], result.skipped.pluck(:identifier).sort
    assert(result.skipped.all? { |entry| entry[:reason].include?("acme/") })
  end

  test "a dependency on an approved public version with the pinned digest is mirrored" do
    base = api_package("base", namespace: "acme")
    record_version(base)
    publish("needs-base", requires: [ [ base ] ])

    result = sync

    assert_empty result.skipped
    assert_equal [ "partner/needs-base" ], PackageVersion.public_catalog.where(namespace: "partner").map(&:identifier)
  end

  test "a dependency pinned to the wrong digest is skipped" do
    base = api_package("base", namespace: "acme")
    record_version(base)
    publish("needs-base", requires: [ [ base, "0" * 64 ] ])

    result = sync

    assert_equal [ "partner/needs-base" ], result.skipped.pluck(:identifier)
  end

  test "a database error while building a package is raised, not recorded as a skip" do
    publish("needs-base", requires: [ [ api_package("base", namespace: "acme") ] ])
    PackageVersion.stubs(:public_catalog).raises(ActiveRecord::StatementInvalid, "connection lost")

    assert_raises(ActiveRecord::StatementInvalid) { sync }
    assert_nil @source.reload.last_commit_sha
  end

  test "more than 200 packages records the error and writes nothing" do
    publish("billing")
    sync
    before = snapshot
    201.times { |index| @repo.put("templates/partner/pkg-#{index}/template.yaml", "x") }
    @repo.commit!

    result = sync

    assert_match(/at most 200/, @source.reload.last_error)
    assert_equal @source.last_error, result.error
    assert_equal before, snapshot
  end

  test "an unreadable revoked.yaml records the error and writes nothing" do
    approve_source!
    publish("billing")
    sync
    before = snapshot
    @repo.put("revoked.yaml", "- { template: partner/billing\n  reason: [ broken").commit!

    sync

    assert_match(/revoked.yaml/, @source.reload.last_error)
    assert_equal before, snapshot
  end

  test "a missing repository or a timeout records the error and never withdraws" do
    approve_source!
    publish("billing")
    sync
    before = snapshot
    commits = "https://api.github.com/repos/partner-corp/flow-pack/commits/main"

    stub_request(:get, commits).to_return(status: 404, body: "{}")
    result = Templates::CatalogSync.new(source: @source).call

    assert_match(/404/, @source.reload.last_error)
    assert_equal @source.last_error, result.error
    assert_equal before, snapshot

    stub_request(:get, commits).to_timeout
    Templates::CatalogSync.new(source: @source).call

    assert_match(/failed/, @source.reload.last_error)
    assert_equal before, snapshot
    assert_equal @repo.head_sha, @source.last_commit_sha
  end

  test "a tarball that is not a tarball records the error and writes nothing" do
    sha = "0123456789abcdef0123456789abcdef01234567"
    stub_request(:get, "https://api.github.com/repos/partner-corp/flow-pack/commits/main").to_return(body: sha)
    stub_request(:get, "https://codeload.github.com/partner-corp/flow-pack/tar.gz/#{sha}").to_return(body: "not a tarball")

    Templates::CatalogSync.new(source: @source).call

    assert_predicate @source.reload.last_error, :present?
    assert_nil @source.last_commit_sha
    assert_empty PackageVersion.public_catalog.where(namespace: "partner")
  end

  test "a successful run clears an earlier error" do
    @source.update!(last_error: "GET failed")
    publish("billing")

    sync

    assert_nil @source.reload.last_error
  end

  test "a package waiting on a dependency is retried at the same commit and reported on the source" do
    dependency = api_package("base", namespace: "acme")
    row = record_version(dependency)
    row.update!(review_state: "held")
    publish("needs-base", requires: [ [ dependency ] ])
    publish("other-pkg")

    sync

    assert_equal "1 package(s) waiting on dependencies: partner/needs-base", @source.reload.last_error
    assert_nil @source.last_commit_sha
    assert_not_nil @source.last_synced_at
    assert_equal [ "partner/other-pkg" ], PackageVersion.public_catalog.where(namespace: "partner").map(&:identifier)

    row.approve!(by: nil)
    sync

    assert_equal %w[partner/needs-base partner/other-pkg], PackageVersion.public_catalog.where(namespace: "partner").map(&:identifier).sort
    assert_nil @source.reload.last_error
    assert_equal @repo.head_sha, @source.last_commit_sha
  end

  CONTAINER_TOOL = {
    "key" => "scan", "name" => "scan", "display_name" => "Scan", "execution_mode" => "container",
    "docker_image" => "ghcr.io/partner/scan@sha256:#{'a' * 64}", "command" => "scan --all"
  }.freeze
  LAUNCHED_SERVER = { "key" => "local", "custom" => { "name" => "Local", "transport" => "stdio", "command" => "npx", "args" => [ "-y", "local-mcp@1.2.3" ] } }.freeze

  test "skipped packages and their reasons are recorded on the source and cleared by a clean run" do
    publish("billing")
    publish("squat", namespace: "acme")

    sync

    assert_equal [ { "identifier" => "acme/squat", "reason" => "namespace acme is not this source's namespace partner" } ], @source.reload.last_skipped

    @repo.remove_template("acme/squat").commit!
    sync

    assert_empty @source.reload.last_skipped
  end

  test "at most 50 skips are recorded" do
    60.times { |n| publish("sq#{n}", namespace: "acme") }

    sync

    assert_equal 50, @source.reload.last_skipped.size
  end

  test "a package with a container tool is skipped with the reason and the others are mirrored" do
    publish("billing")
    publish("scanner", extra: { "tools" => [ CONTAINER_TOOL ] })

    result = sync

    assert_equal [ "partner/billing" ], PackageVersion.public_catalog.where(namespace: "partner").map(&:identifier)
    skipped = result.skipped.find { |entry| entry[:identifier] == "partner/scanner" }
    assert_match(/container tool/, skipped[:reason])
  end

  test "a package with an MCP server that launches a command is skipped with the reason" do
    publish("local", extra: { "mcp_servers" => [ LAUNCHED_SERVER ] })

    result = sync

    assert_empty PackageVersion.public_catalog.where(namespace: "partner")
    assert_match(/MCP server that launches a command/, result.skipped.sole[:reason])
  end

  def connector_package(slug, target:, targets:, path: "snapshots/connectors/srv.json")
    manifest = JSON.generate("name" => "acme/srv", "version" => "1.0.0", "targets" => targets)
    base = api_package(slug, namespace: "partner")
    server = { "key" => "srv", "connector" => { "name" => "acme/srv", "version" => "1.0.0", "target" => target,
                                                "manifest" => { "path" => path, "sha256" => Digest::SHA256.hexdigest(manifest) } } }
    Templates::Package.new(definition: base.definition.merge("mcp_servers" => [ server ]), files: base.files.merge(path => manifest))
  end

  PACKAGE_TARGET = { "id" => "package:npm:srv", "kind" => "package", "transport" => "stdio", "runtime" => "npx", "identifier" => "srv",
                     "version" => "1.0.0", "version_pinned" => true, "supported" => true, "inputs" => [] }.freeze
  REMOTE_TARGET = { "id" => "remote:http:https://mcp.example.com/mcp", "kind" => "remote", "transport" => "http",
                    "url" => "https://mcp.example.com/mcp", "supported" => true, "inputs" => [] }.freeze

  test "a package whose connector installs a package target that launches a command is skipped with the reason" do
    @repo.add_package(connector_package("local", target: "package:npm:srv", targets: [ PACKAGE_TARGET ])).commit!

    result = sync

    assert_empty PackageVersion.public_catalog.where(namespace: "partner")
    assert_match(/mcp_servers\.srv: .*connector.*launches a command/, result.skipped.sole[:reason])
    assert_match(/connector/, @source.reload.last_skipped.sole["reason"])
  end

  test "a package whose connector target is remote is mirrored" do
    @repo.add_package(connector_package("remote-one", target: REMOTE_TARGET["id"], targets: [ REMOTE_TARGET, PACKAGE_TARGET ])).commit!

    sync

    assert_equal [ "partner/remote-one" ], PackageVersion.public_catalog.where(namespace: "partner").map(&:identifier)
  end

  test "a package whose connector manifest or target cannot be resolved is skipped" do
    @repo.add_package(connector_package("ghost", target: "remote:http:https://nowhere.example.com", targets: [ REMOTE_TARGET ])).commit!

    result = sync

    assert_empty PackageVersion.public_catalog.where(namespace: "partner")
    assert_match(/connector/, result.skipped.sole[:reason])
  end

  test "a package with invalid bytes is skipped and the others are mirrored without raising" do
    publish("billing")
    @repo.put("templates/partner/broken/template.yaml", "name: \xFF\xFE\n".b)
    @repo.put("templates/partner/broken2/template.yaml", "format_version: 1\nnamespace: partner\nslug: broken2\nversion: [1\n")

    result = sync

    assert_equal [ "partner/billing" ], PackageVersion.public_catalog.where(namespace: "partner").map(&:identifier)
    assert_equal %w[partner/broken partner/broken2], result.skipped.pluck(:identifier).sort
    assert_nil @source.reload.last_error
  end

  test "a tarball over the size limit records the error and writes nothing" do
    sha = "0123456789abcdef0123456789abcdef01234567"
    stub_request(:get, "https://api.github.com/repos/partner-corp/flow-pack/commits/main").to_return(body: sha)
    stub_request(:get, "https://codeload.github.com/partner-corp/flow-pack/tar.gz/#{sha}")
      .to_return(body: "x" * (Templates::RepositoryClient::MAX_TARBALL_BYTES + 1))

    Templates::CatalogSync.new(source: @source).call

    assert_match(/larger than/, @source.reload.last_error)
    assert_nil @source.last_commit_sha
    assert_empty PackageVersion.public_catalog.where(namespace: "partner")
  end

  class SuspendingRepository < FakeTemplatesRepository
    attr_accessor :source

    def tarball(sha)
      CatalogSource.where(id: source.id).update_all(status: "suspended", suspension_reason: "abuse")
      super
    end
  end

  def head_lock_held?(namespace, slug)
    sql = CatalogTemplate.sanitize_sql_array([ <<~SQL.squish, "catalog_head:#{namespace}/#{slug}" ])
      SELECT EXISTS (
        SELECT 1 FROM pg_locks
        WHERE locktype = 'advisory' AND pid = pg_backend_pid() AND granted
          AND ((classid::bigint << 32) | objid::bigint) = hashtextextended(?, 0)
      )
    SQL
    CatalogTemplate.connection.select_value(sql)
  end

  test "writing a head takes the lock approvals use for that package" do
    approve_source!
    publish("billing")

    sync

    assert head_lock_held?("partner", "billing")
    assert_not head_lock_held?("partner", "other")
  end

  test "a source suspended while its repository is being fetched writes nothing" do
    approve_source!
    repo = SuspendingRepository.new
    repo.source = @source
    repo.put("namespaces.yaml", "[]")
    repo.add_package(api_package("billing", namespace: "partner", version: 1)).commit!

    result = Templates::CatalogSync.new(client: repo, source: @source).call

    assert_empty PackageVersion.public_catalog.where(namespace: "partner")
    assert_nil head
    assert_nil CatalogNamespace.find_by(name: "partner")
    assert_equal [ nil, nil, nil ], [ @source.reload.last_commit_sha, @source.last_error, @source.last_synced_at ]
    assert_equal 0, result.upserted
    assert_match(/suspended/, result.error)
  end

  test "every package the run can touch is locked, in sorted order, before the first write" do
    approve_source!
    publish("gone")
    publish("billing")
    sync
    @repo.remove_template("partner/gone").commit!
    publish("zeta")
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }

    sync
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    keys = statements.filter_map { |sql| sql[/catalog_head:[\w\/-]+/] if sql.include?("pg_advisory_xact_lock") }
    first_write = statements.index { |sql| sql.match?(/\A\s*(INSERT|UPDATE|DELETE)/i) }
    lock_indexes = statements.each_index.select { |i| statements[i].include?("pg_advisory_xact_lock") }
    assert_equal %w[catalog_head:partner/billing catalog_head:partner/gone catalog_head:partner/zeta], keys.first(3)
    assert_operator lock_indexes.first(3).last, :<, first_write, statements.first(10).join("\n")
  end
end
