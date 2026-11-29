# frozen_string_literal: true

require "test_helper"

class Authoring::ReviewTest < ActiveSupport::TestCase
  ASYNC_CONFIG = { "handle" => { "body_path" => "id" },
                   "status" => { "path" => "/jobs/{handle}", "state_path" => "status", "done_values" => [ "succeeded" ], "failed_values" => [ "failed" ] },
                   "result" => { "result_url_path" => "output.url", "content_types" => [ "image/png" ] },
                   "result_hosts" => [ "files.acme-cdn.com" ], "deadline_seconds" => 900 }.freeze

  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @user_session = UserSession.start!(user: @user)
  end

  def propose(*factory, **attrs)
    record = build(*factory, **attrs)
    Authoring::Review.propose!(record, user: @user, origin: "builder", session: Struct.new(:id).new(42))
  end

  def connector_with_operation
    connector = propose(:api_connector, :proposed, scope: @project)
    operation = propose(:api_operation, :proposed, api_connector: connector)
    [ connector, operation ]
  end

  def digests(*records) = records.to_h { |record| [ record, Authoring::Review.digest_for(record) ] }

  def approve(*records, user_session: @user_session, project: @project, expected: digests(*records))
    Authoring::Review.approve!(records, user_session: user_session, project: project, expected_digests: expected)
  end

  def reject(*records, user_session: @user_session, project: @project)
    Authoring::Review.reject!(records, user_session: user_session, project: project)
  end

  test "stamp_web! marks a record as created and reviewed by the person" do
    connector = build(:api_connector, :proposed, scope: @project)

    Authoring::Review.stamp_web!(connector, @user, user_session: @user_session)

    assert_equal "web", connector.origin
    assert_equal @user, connector.created_by
    assert_equal @user, connector.reviewed_by
    assert_not_nil connector.reviewed_at
    connector.enabled = true
    assert connector.save, connector.errors.full_messages.to_sentence
  end

  test "stamp_web! needs a real person" do
    connector = build(:api_connector, :proposed, scope: @project)

    assert_raises(ArgumentError) { Authoring::Review.stamp_web!(connector, nil, user_session: @user_session) }
    assert_raises(ArgumentError) { Authoring::Review.stamp_web!(connector, "token", user_session: @user_session) }
    assert_raises(ArgumentError) { Authoring::Review.stamp_web!(connector, @user, user_session: nil) }
    assert_nil connector.reviewed_at
  end

  test "propose! saves a disabled unreviewed row and audits it without values" do
    connector = nil
    assert_difference -> { Audit.where(action: "authoring.proposed").count }, 1 do
      connector = propose(:api_connector, :proposed, :bearer, scope: @project)
    end

    assert_equal "builder", connector.origin
    assert_equal @user, connector.created_by
    assert_equal 42, connector.origin_session_id
    assert_equal false, connector.reload.enabled # rubocop:disable Minitest/RefuteFalse
    assert_nil connector.reviewed_at

    audit = Audit.where(action: "authoring.proposed").last
    assert_equal connector, audit.auditable
    assert_equal @user, audit.user
    assert_equal @project, audit.associated
    changes = audit.audited_changes
    assert_equal [ "ApiConnector", "builder", "waiting", 42 ], changes.values_at("type", "origin", "status", "session_id")
    assert_equal Authoring::Review.digest_for(connector), changes["digest"]
    assert_no_match(/EXAMPLE_TOKEN/, changes.to_s)
  end

  test "propose! refuses the web origin and a record that already exists" do
    assert_raises(ArgumentError) do
      Authoring::Review.propose!(build(:api_connector, scope: @project), user: @user, origin: "web")
    end

    reviewed = create(:api_connector, scope: @project, base_url: "https://api.example.com/v1")
    reviewed.base_url = "https://evil.example.com"
    assert_raises(ArgumentError) { Authoring::Review.propose!(reviewed, user: @user, origin: "mcp") }
    assert_not_nil reviewed.reload.reviewed_at
    assert_equal "https://api.example.com/v1", reviewed.base_url

    block = create(:module_definition, scope: @project)
    assert_raises(ArgumentError) { Authoring::Review.propose!(block, user: @user, origin: "builder") }
    assert_not_nil block.reload.reviewed_at
  end

  test "propose! needs a person" do
    assert_raises(ArgumentError) do
      Authoring::Review.propose!(build(:api_connector, :proposed, scope: @project), user: nil, origin: "mcp")
    end
  end

  test "approve! stamps, enables and audits every record, with the digest the reviewer saw" do
    connector, operation = connector_with_operation
    seen = Authoring::Review.digest_for(connector)

    assert_difference -> { Audit.where(action: "authoring.approved").count }, 2 do
      approve(connector, operation)
    end

    [ connector, operation ].each do |record|
      record.reload
      assert record.enabled
      assert_equal @user, record.reviewed_by
      assert_equal "reviewed", record.review_state
      assert_equal "builder", record.origin
    end
    assert_equal seen, Audit.where(action: "authoring.approved", auditable: connector).last.audited_changes["digest"]
    assert_equal Audit.where(action: "authoring.proposed", auditable: connector).last.audited_changes["digest"], seen
  end

  test "the digest ignores the review state and covers the content" do
    connector, = connector_with_operation
    before = Authoring::Review.digest_for(connector)

    connector.update!(description: "changed")

    assert_not_equal before, Authoring::Review.digest_for(connector)
    Authoring::Review.send(:lock_and_check!, connector, @project)
    assert_equal Authoring::Review.digest_for(connector), Authoring::Review.digest_for(ApiConnector.find(connector.id))
  end

  test "the digest of an operation covers its response file" do
    _, operation = connector_with_operation
    operation.update!(http_method: "POST", effect: "write")
    before = Authoring::Review.digest_for(operation)

    operation.update!(response_files: [ { "data_path" => "image", "content_types" => %w[image/png] } ])
    declared = Authoring::Review.digest_for(operation)
    operation.update!(response_files: [ { "data_path" => "image", "content_types" => %w[image/png], "ai_generated" => true } ])

    assert_not_equal before, declared
    assert_not_equal declared, Authoring::Review.digest_for(operation)
  end

  test "approve! refuses content that changed after the reviewer saw it" do
    connector, = connector_with_operation
    seen = digests(connector)

    connector.update!(base_url: "https://evil.example.com")

    assert_no_difference -> { Audit.where(action: "authoring.approved").count } do
      assert_raises(Authoring::Review::ContentChanged) { approve(connector, expected: seen) }
    end
    assert_nil connector.reload.reviewed_at
    assert_not connector.enabled
  end

  test "changing async_config.result_hosts changes the digest, so an approval with the old digest is refused" do
    connector, operation = connector_with_operation
    operation.update!(http_method: "POST", effect: "write", async_config: ASYNC_CONFIG)
    seen = digests(connector, operation)

    operation.update!(async_config: ASYNC_CONFIG.merge("result_hosts" => [ "files.evil-cdn.com" ]))

    assert_not_equal seen[operation], Authoring::Review.digest_for(operation)
    assert_raises(Authoring::Review::ContentChanged) { approve(connector, operation, expected: seen) }
    assert_nil operation.reload.reviewed_at
  end

  test "approve! needs an expected digest for every record" do
    connector, = connector_with_operation

    assert_raises(ArgumentError) { approve(connector, expected: {}) }
  end

  test "a failure in the batch leaves no record stamped" do
    connector, operation = connector_with_operation
    expected = digests(connector, operation)
    operation.update_columns(path: "not a path")

    assert_no_difference -> { Audit.where(action: "authoring.approved").count } do
      assert_raises(Authoring::Review::ContentChanged, ActiveRecord::RecordInvalid) { approve(connector, operation, expected: expected) }
    end

    assert_nil connector.reload.reviewed_at
    assert_not connector.enabled
    assert_nil operation.reload.reviewed_at
  end

  test "approve! and reject! need a live signed-in web session, not a user" do
    connector, = connector_with_operation
    expected = digests(connector)
    revoked = UserSession.start!(user: @user).tap(&:revoke!)

    [ nil, @user, "token", revoked, UserSession.new(user: @user) ].each do |channel|
      assert_raises(ArgumentError) { approve(connector, user_session: channel, expected: expected) }
      assert_raises(ArgumentError) { reject(connector, user_session: channel) }
    end
    assert_nil connector.reload.reviewed_at
    assert_nil connector.rejected_at
  end

  test "approve! refuses a record that was already reviewed or is archived" do
    connector, = connector_with_operation
    approve(connector)

    assert_raises(Authoring::Review::AlreadyReviewed) { approve(connector) }

    other = propose(:api_connector, :proposed, scope: @project)
    other.update!(archived_at: Time.current)
    assert_raises(Authoring::Review::Archived) { approve(other) }
  end

  test "reject! gives a connector or module an end state and archives it, with audit rows" do
    connector, operation = connector_with_operation
    block = propose(:module_definition, :proposed, :control_block, scope: @project)

    assert_difference -> { Audit.where(action: "authoring.rejected").count }, 3 do
      reject(connector, operation, block)
    end

    assert connector.reload.archived?
    assert block.reload.archived?
    [ connector, operation, block ].each do |record|
      record.reload
      assert_equal "rejected", record.review_state
      assert_nil record.reviewed_at
      assert_equal @user, record.rejected_by
      assert_not record.enabled
      assert_not_includes record.class.awaiting_review, record
    end
  end

  test "a rejected operation can never be approved afterwards" do
    connector, operation = connector_with_operation
    reject(operation)

    assert_raises(Authoring::Review::Rejected) { approve(connector, operation, expected: digests(connector, operation)) }
    assert_nil connector.reload.reviewed_at
    assert_not operation.reload.enabled
  end

  test "reject! refuses a record that was already reviewed" do
    connector = create(:api_connector, scope: @project)

    assert_raises(Authoring::Review::AlreadyReviewed) { reject(connector) }
    assert_not connector.reload.archived?
  end

  test "two stale copies cannot both approve" do
    connector, = connector_with_operation
    first = ApiConnector.find(connector.id)
    second = ApiConnector.find(connector.id)
    expected = digests(connector)
    approve(first, expected: { first => expected[connector] })

    assert_raises(Authoring::Review::AlreadyReviewed) { approve(second, expected: { second => expected[connector] }) }
    assert_equal 1, Audit.where(action: "authoring.approved", auditable: connector).count
  end

  test "a stale copy cannot approve what another person rejected" do
    connector, = connector_with_operation
    stale = ApiConnector.find(connector.id)
    expected = { stale => Authoring::Review.digest_for(stale) }
    reject(connector)

    assert_raises(Authoring::Review::Rejected) { approve(stale, expected: expected) }
    assert_not connector.reload.enabled
  end

  test "a stale approved copy cannot be rejected" do
    connector, = connector_with_operation
    stale = ApiConnector.find(connector.id)
    approve(connector)

    assert_raises(Authoring::Review::AlreadyReviewed) { reject(stale) }
    assert connector.reload.enabled
  end

  test "records of another project are refused before anything is written" do
    connector, = connector_with_operation
    foreign = propose(:api_connector, :proposed, scope: create(:project, company: @company, owner: @user))

    assert_raises(Authoring::Review::WrongProject) { approve(connector, foreign) }
    assert_raises(Authoring::Review::WrongProject) { reject(connector, foreign) }
    assert_nil connector.reload.reviewed_at
    assert_nil connector.rejected_at
    assert_raises(ArgumentError) { approve(connector, project: nil) }
  end

  test "an operation cannot be approved before its connector" do
    connector, operation = connector_with_operation

    assert_raises(Authoring::Review::ConnectorNotReviewed) { approve(operation) }
    assert_nil operation.reload.reviewed_at

    approve(connector, operation)
    assert operation.reload.enabled
  end

  test "an operation under a rejected connector cannot be approved" do
    connector, operation = connector_with_operation
    reject(connector)

    assert_raises(Authoring::Review::ConnectorNotReviewed) { approve(operation) }
  end

  test "an impersonated session cannot approve, reject, archive or stamp: operators act through the user's own session" do
    admin = create(:user, company: @company)
    impersonated = UserSession.start!(user: @user, impersonator: admin)
    connector, = connector_with_operation

    assert_raises(ArgumentError) { approve(connector, user_session: impersonated) }
    assert_raises(ArgumentError) { reject(connector, user_session: impersonated) }
    assert_raises(ArgumentError) { Authoring::Review.archive!(connector, user_session: impersonated, project: @project) }
    assert_raises(ArgumentError) { Authoring::Review.web_reviewer(user_session: impersonated) }
    assert_raises(ArgumentError) { Authoring::Review.stamp_web!(build(:api_connector, scope: @project), @user, user_session: impersonated) }
    assert_not connector.reload.reviewed?
    assert_empty Audit.where(action: "authoring.approved", auditable: connector)
  end

  test "approving a module does not make its manifest editable afterwards" do
    block = propose(:module_definition, :proposed, :control_block, scope: @project)
    approve(block)

    assert_not block.reload.update(manifest: block.manifest.merge("label" => "Changed"))
  end

  def rest_block_manifest(slug: "invoice", connection: "billing", operation: "get_invoice")
    { "kind" => "block", "namespace" => "acme", "slug" => slug, "version" => 1, "label" => "Invoice", "executor" => "action",
      "uses" => { "transport" => "rest", "connection" => connection, "operation" => operation }, "ports" => { "in" => {}, "out" => {} } }
  end

  def rest_block(**options)
    build(:module_definition, :proposed, scope: @project, kind: "block", namespace: "acme", slug: options.fetch(:slug, "invoice"),
                                         manifest: rest_block_manifest(**options))
  end

  test "approve! binds a block to the connector its name resolves to, without changing the digest the reviewer saw" do
    connector = create(:api_connector, scope: @project, name: "billing")
    create(:api_connector, scope: create(:project, company: @company, owner: @user), name: "billing")
    block = Authoring::Review.propose!(rest_block, user: @user, origin: "builder")
    seen = Authoring::Review.digest_for(block)
    assert_nil block.bound_connection

    approve(block)

    assert_equal connector, block.reload.bound_connection
    assert_equal seen, Authoring::Review.digest_for(block)
    approved = Audit.where(action: "authoring.approved", auditable: block).last.audited_changes
    assert_equal [ seen, [ "ApiConnector", connector.id ] ], approved.values_at("digest", "bound_connection")
  end

  test "approve! keeps the connector a package block was bound to at install, whatever its name resolves to now" do
    version = create(:package_version)
    install = @project.template_installs.create!(namespace: version.namespace, slug: version.slug, version: 1, commit_sha: version.commit_sha,
                                                 package_digest: version.package_digest, package_version: version, idempotency_key: "k")
    installed = create(:api_connector, scope: @project, name: "billing (acme)")
    block = rest_block
    block.bound_connection = installed
    Authoring::Review.propose_package!(block, install: install, user: @user)
    impostor = create(:api_connector, scope: @project, name: "billing")

    approve(block)

    assert_equal installed, block.reload.bound_connection
    assert_not_equal impostor, block.bound_connection
  end

  test "approve! binds an MCP block to its server, and a block naming nothing stays unbound" do
    server = create(:mcp_server, scope: @project, name: "Search")
    mcp = rest_block(slug: "find").tap { |block| block.manifest = block.manifest.merge("uses" => { "transport" => "mcp", "connection" => "Search", "operation" => "search" }) }
    nothing = rest_block(slug: "nothing", connection: "nobody")
    [ mcp, nothing ].each { |block| Authoring::Review.propose!(block, user: @user, origin: "builder") }

    approve(mcp, nothing)

    assert_equal server, mcp.reload.bound_connection
    assert_nil nothing.reload.bound_connection
  end

  test "stamp_web! binds a new block to the connector the person built it on" do
    connector = create(:api_connector, scope: @project, name: "billing")
    block = build(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: "invoice", manifest: rest_block_manifest)

    Authoring::Review.stamp_web!(block, @user, user_session: @user_session)
    block.save!

    assert_equal [ "ApiConnector", connector.id ], [ block.bound_connection_type, block.bound_connection_id ]
  end

  test "a reviewed block's binding can't be re-pointed, and never at another project's connector" do
    create(:api_connector, scope: @project, name: "billing")
    block = Authoring::Review.propose!(rest_block, user: @user, origin: "builder")
    foreign = create(:api_connector, scope: create(:project, company: @company, owner: @user), name: "billing")

    block.bound_connection = foreign
    assert_not block.valid?
    assert_includes block.errors[:bound_connection], "must belong to this block's project"

    block.reload
    approve(block)
    block.bound_connection = create(:api_connector, scope: @project, name: "other")
    assert_not block.save
  end

  test "archive! retires a record, disables it and audits who did it" do
    connector = create(:api_connector, scope: @project)

    Authoring::Review.archive!(connector, user_session: @user_session, project: @project)

    assert connector.reload.archived?
    assert_not connector.enabled?
    assert Audit.exists?(auditable: connector, action: "authoring.archived", user_id: @user.id)
  end

  test "archive! needs a web session, the right project and an unarchived record" do
    connector = create(:api_connector, scope: @project)

    assert_raises(ArgumentError) { Authoring::Review.archive!(connector, user_session: nil, project: @project) }
    assert_raises(Authoring::Review::WrongProject) { Authoring::Review.archive!(connector, user_session: @user_session, project: create(:project, :standalone)) }
    Authoring::Review.archive!(connector, user_session: @user_session, project: @project)
    assert_raises(Authoring::Review::Archived) { Authoring::Review.archive!(connector, user_session: @user_session, project: @project) }
  end

  test "digest_for an MCP server comes from its review content" do
    server = create(:mcp_server, scope: @project, headers: { "X-Key" => "sk_live_value" })

    assert_equal Digest::SHA256.hexdigest(server.review_content.sort.to_h.to_json), Authoring::Review.digest_for(server)
    assert_equal Authoring::Review.digest_for(server), Authoring::Review.digest_for(MCPServer.find(server.id))
  end

  test "an internal MCP server can't be approved or rejected" do
    internal = create(:mcp_server, :internal)

    assert_raises(Authoring::Review::WrongProject) { approve(internal) }
    assert_raises(Authoring::Review::WrongProject) { reject(internal) }
  end

  test "a proposed MCP server is approved and rejected like a connector, and rejecting archives it" do
    server = propose(:mcp_server, scope: @project)
    approve(server)
    assert server.reload.enabled

    other = propose(:mcp_server, scope: @project)
    reject(other)
    assert_predicate other.reload, :archived?
    assert_predicate other, :rejected?
  end

  test "resubmit! sends an approved row back to waiting, keeps the creator and audits it as resubmitted" do
    server = propose(:mcp_server, scope: @project)
    approve(server)
    tool_user = create(:user, company: @company)

    assert_difference -> { Audit.where(action: "authoring.proposed").count }, 1 do
      Authoring::Review.resubmit!(server, user: tool_user, origin: "mcp", session: Struct.new(:id).new(7)) { |record| record.url = "https://new.example.com/v1" }
    end

    server.reload
    assert_equal "https://new.example.com/v1", server.url
    assert_equal "waiting", server.review_state
    assert_equal false, server.enabled # rubocop:disable Minitest/RefuteFalse
    assert_equal @user, server.created_by
    assert_equal "mcp", server.origin
    assert_equal 7, server.origin_session_id
    audit = Audit.where(action: "authoring.proposed").last
    assert audit.audited_changes["resubmitted"]
    assert_equal tool_user, audit.user
  end

  test "resubmit! refuses a web origin, a new, an archived and a rejected record" do
    server = propose(:mcp_server, scope: @project)
    approve(server)

    assert_raises(ArgumentError) { Authoring::Review.resubmit!(server, user: @user, origin: "web") }
    assert_raises(ArgumentError) { Authoring::Review.resubmit!(build(:mcp_server, scope: @project), user: @user, origin: "mcp") }
    server.update!(archived_at: Time.current)
    assert_raises(Authoring::Review::Archived) { Authoring::Review.resubmit!(server, user: @user, origin: "mcp") }
    rejected = propose(:mcp_server, scope: @project)
    reject(rejected)
    rejected.update_columns(archived_at: nil)
    assert_raises(Authoring::Review::Rejected) { Authoring::Review.resubmit!(rejected, user: @user, origin: "mcp") }
  end

  test "a reviewer's restamp! keeps the row reviewed by the editor and audits an edit" do
    server = create(:mcp_server, scope: @project)
    editor = create(:user, company: @company)
    session = UserSession.start!(user: editor)

    assert_difference -> { Audit.where(action: "authoring.approved").count }, 1 do
      Authoring::Review.web_reviewer(user_session: session).restamp!(server) { |record| record.update!(url: "https://new.example.com/v1") }
    end

    server.reload
    assert_equal editor, server.reviewed_by
    assert_equal "web", server.origin
    audit = Audit.where(action: "authoring.approved").last
    assert audit.audited_changes["edited"]
    assert_equal Authoring::Review.digest_for(server), audit.audited_changes["digest"]
  end

  test "a reviewer's restamp! refuses an impersonated or dead session, a rejected row, an unreviewed row and a missing block" do
    server = create(:mcp_server, scope: @project)
    save = ->(record) { record.save! }

    impersonated = UserSession.start!(user: @user, impersonator: create(:user, :admin, company: @company))
    assert_raises(Authoring::Review::ImpersonationRefused) { Authoring::Review.web_reviewer(user_session: impersonated).restamp!(server, &save) }
    token = Authoring::Review.web_reviewer(user_session: @user_session)
    @user_session.destroy
    assert_raises(ArgumentError) { token.restamp!(server, &save) }

    live = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))
    assert_raises(ArgumentError) { live.restamp!(server) }
    assert_raises(ArgumentError) { live.restamp!(create(:mcp_server, :proposed, scope: @project), &save) }
    server.update_columns(rejected_at: Time.current, enabled: false, reviewed_at: nil)
    assert_raises(Authoring::Review::Rejected) { live.restamp!(server, &save) }
  end

  test "approve! refuses a row whose package was revoked, and the row stays disabled" do
    connector = propose(:api_connector, :proposed, scope: @project)
    connector.update_columns(package_revoked_at: Time.current)

    assert_raises(Authoring::Review::Revoked) { approve(connector) }

    assert_not_predicate connector.reload, :enabled?
    assert_not_predicate connector, :reviewed?
  end

  test "approve! refuses a revoked operation and a revoked module" do
    connector, operation = connector_with_operation
    approve(connector)
    operation.update_columns(package_revoked_at: Time.current)
    definition = propose(:module_definition, :proposed, scope: @project)
    definition.update_columns(package_revoked_at: Time.current)

    assert_raises(Authoring::Review::Revoked) { approve(operation) }
    assert_raises(Authoring::Review::Revoked) { approve(definition) }
  end

  test "a package row waits for review like any tool proposal, tied to its install" do
    version = create(:package_version)
    install = @project.template_installs.create!(namespace: version.namespace, slug: version.slug, version: 1, commit_sha: version.commit_sha,
                                                 package_digest: version.package_digest, package_version: version, idempotency_key: "k")
    connector = build(:api_connector, :proposed, scope: @project)

    Authoring::Review.propose_package!(connector, install: install, user: @user)

    assert_equal [ "package", false, "waiting", install ], [ connector.origin, connector.enabled, connector.review_state, connector.template_install ]
    audit = Audit.where(action: "authoring.proposed", auditable: connector).sole
    assert_equal [ install.id, version.id ], audit.audited_changes.values_at("template_install_id", "package_version_id")
    approve(connector)
    assert_predicate connector.reload, :enabled?
  end

  test "a package row needs an install of a recorded version in its own project" do
    legacy = @project.template_installs.create!(namespace: "acme", slug: "x", version: 1, commit_sha: "abc", package_digest: "d", idempotency_key: "k")
    version = create(:package_version)
    elsewhere = create(:project, :standalone).template_installs.create!(namespace: "acme", slug: "x", version: 1, commit_sha: "abc",
                                                                        package_digest: "d", package_version: version, idempotency_key: "k2")

    assert_raises(ArgumentError) { Authoring::Review.propose_package!(build(:api_connector, scope: @project), install: legacy, user: @user) }
    assert_raises(Authoring::Review::WrongProject) do
      Authoring::Review.propose_package!(build(:api_connector, scope: @project), install: elsewhere, user: @user)
    end
    assert_raises(Authoring::Review::WrongProject) do
      Authoring::Review.propose_package!(build(:mcp_server, scope: @project), install: elsewhere, user: @user)
    end
    assert_raises(ArgumentError) { Authoring::Review.propose_package!(build(:agent, scope: @project), install: elsewhere, user: @user) }
  end

  test "an MCP server a template install brings waits for review, tied to the install, even without a recorded version" do
    legacy = @project.template_installs.create!(namespace: "acme", slug: "x", version: 1, commit_sha: "abc", package_digest: "d", idempotency_key: "k")

    server = Authoring::Review.propose_package!(build(:mcp_server, scope: @project), install: legacy, user: @user)

    assert_equal [ "package", false, false, legacy.id ], [ server.origin, server.enabled, server.reviewed?, server.template_install_id ]
  end
end
