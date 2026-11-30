# frozen_string_literal: true

require "test_helper"

class Packages::PublisherTest < ActiveSupport::TestCase
  include CompositeHelper

  TOKEN_VALUE = "tok-live-value-9f3"

  setup do
    build_composite_project
    resolve_hosts_publicly!
    @secret = create(:config_item, scope: @project, name: "BILLING_TOKEN", item_type: :secret, value: TOKEN_VALUE)
    @connector.update!(auth_type: "bearer", auth_config: { "config_item_name" => "BILLING_TOKEN" })
    @block = create(:module_definition, scope: @project, kind: "block", namespace: "local", slug: "get-invoice", version: 1,
                                        bound_connection: @connector, manifest: block_manifest)
    @session = UserSession.start!(user: @user)
  end

  def block_manifest
    { "kind" => "block", "namespace" => "local", "slug" => "get-invoice", "version" => 1, "label" => "Get invoice",
      "executor" => "action", "effect" => "read", "ports" => { "in" => {}, "out" => { "invoice" => "aixle/string@1" } },
      "uses" => { "transport" => "rest", "connection" => "billing", "operation" => "get_invoice" } }
  end

  def publish(version: 1, slug: "billing", project: @project, session: @session, **options)
    Packages::Publisher.publish!(project: project, user_session: session, slug: slug, name: "Billing", summary: "Invoices", version: version,
                                 api_connector_ids: [ @connector.id ], module_definition_ids: [ @block.id ], **options)
  end

  def refusal(**options) = assert_raises(Packages::Publisher::Refused) { publish(**options) }.message

  test "publishes the connector and the block as version 1 of the company's own namespace" do
    row = publish

    assert_equal [ @company.id, @company.slug, "billing", 1, "api" ], row.values_at(:company_id, :namespace, :slug, :version, :kind)
    assert_equal [ @user.id, @project.id ], [ row.published_by_id, row.source_project_id ]
    assert_nil row.commit_sha
    assert_equal "#{@company.slug}/get-invoice", row.to_package.modules.first["ref"].split("@").first
    assert_equal row.package_digest, row.to_package.digest
    assert_equal [ row ], PackageVersion.for_company(@company).to_a
    assert_equal [], PackageVersion.public_catalog.to_a
    assert_includes row.to_package.api_connectors.sole["operations"].pluck("name"), "get_invoice"
  end

  test "no secret value, id or project detail leaves with the package" do
    row = publish

    everything = [ row.definition.to_json, *row.to_package.files.values ].join("\n")
    assert_not_includes everything, TOKEN_VALUE
    assert_not_includes everything, @secret.id.to_s + '"'
    assert_equal [ { "name" => "BILLING_TOKEN" } ], row.definition.dig("requires", "secrets").map { |s| s.slice("name") }
    assert_no_match(/_id\b/, everything)
  end

  test "the reviewer role reaches the package" do
    approval = create(:step, workflow: @workflow, name: "Sign off", position: 1, kind: "approval", agent: nil,
                             kind_config: { "reviewers" => [ { "type" => "user", "id" => @user.id } ] })

    row = publish(workflow_ids: [ @workflow.id ], reviewer_labels: { approval.id.to_s => "  Account manager\n" })

    placeholder = row.definition["workflows"].sole["steps"].sole.dig("kind_config", "reviewer_placeholder")
    assert_equal({ "label" => "Account manager", "required" => true }, placeholder)
    assert_no_match(/"id":\s*#{@user.id}\b/, row.definition.to_json)
  end

  test "writes a package.published audit with the ref, digest and trust" do
    row = publish

    audit = Audit.where(action: "package.published").sole
    assert_equal [ row, @project, @user ], [ audit.auditable, audit.associated, audit.user ]
    assert_equal [ "#{@company.slug}/billing@1", row.package_digest, "company" ], audit.audited_changes.values_at("ref", "digest", "trust")
  end

  test "a version is never published twice, and a lower one is refused" do
    row = publish
    digest = row.package_digest

    assert_match(/already published/, refusal(version: 1))
    @connector.update!(description: "changed since")
    assert_match(/already published/, refusal(version: 1))
    assert_equal [ digest ], PackageVersion.for_company(@company).pluck(:package_digest)

    second = publish(version: 3)
    assert_match(/publish version 4 or higher/, refusal(version: 2))
    assert_equal [ 1, 3 ], PackageVersion.for_company(@company).order(:version).pluck(:version)
    assert_equal 3, second.version
  end

  test "the version is a whole number of one or more" do
    %w[0 -1 x 1.5].each { |bad| assert_match(/whole number/, refusal(version: bad)) }
  end

  test "an unreviewed connector, or a block that waits for review, is refused with the exporter's reason" do
    @connector.update_columns(reviewed_at: nil, enabled: false)

    assert_match(/waiting for review/, refusal)
    assert_empty PackageVersion.all
  end

  test "a connector of another project is refused" do
    other = create(:api_connector, scope: create(:project, company: @company, owner: @user), name: "elsewhere")

    assert_match(/not in this project/, refusal(api_connector_ids: [ other.id ], module_definition_ids: []))
  end

  test "nothing chosen is refused" do
    message = assert_raises(Packages::Publisher::Refused) do
      Packages::Publisher.publish!(project: @project, user_session: @session, slug: "x", name: "X", version: 1)
    end.message
    assert_match(/at least one/, message)
  end

  test "an impersonated session is refused and nothing is written" do
    impersonated = UserSession.start!(user: @user, impersonator: create(:user, :admin, company: @company))

    assert_raises(Authoring::Review::ImpersonationRefused) { publish(session: impersonated) }
    assert_empty PackageVersion.all
    assert_empty Audit.where(action: "package.published")
  end

  test "a missing or ended session is refused" do
    assert_raises(ArgumentError) { publish(session: nil) }
    ended = UserSession.start!(user: @user)
    ended.update_columns(revoked_at: Time.current)
    assert_raises(ArgumentError) { publish(session: ended) }
    assert_empty PackageVersion.all
  end

  test "a viewer of the project, or a company without the feature, can't publish" do
    viewer = create(:user, company: @company, membership_role: :viewer)
    @project.add_collaborator(viewer)

    assert_match(/can't publish/, refusal(session: UserSession.start!(user: viewer)))

    FeatureFlag.find_by!(key: "workflow_action_steps").overrides.destroy_all
    Current.feature_snapshot = nil
    assert_match(/can't publish/, refusal)
  end

  test "a package that requires an installed private dependency pins its exact version and digest" do
    base = api_package("base-api", namespace: @company.slug)
    base_version = record_version(base, company: @company, publisher: @user)
    install = TemplateInstall.create!(project: @project, namespace: @company.slug, slug: "base-api", version: 1, package_digest: base.digest,
                                      idempotency_key: SecureRandom.hex(4), package_version: base_version)
    dependent = create(:api_connector, scope: @project, name: "from base", template_install: install)

    row = publish(api_connector_ids: [ @connector.id, dependent.id ])

    assert_equal [ { "ref" => "#{@company.slug}/base-api@1", "digest" => base.digest, "source" => "company" } ],
                 row.definition.dig("requires", "packages")
    assert_not_includes row.to_package.api_connectors.pluck("name"), "from base"
  end

  test "a dependency that has been withdrawn since is refused, so nothing unusable is published" do
    base = api_package("base-api", namespace: @company.slug)
    base_version = record_version(base, company: @company, publisher: @user)
    install = TemplateInstall.create!(project: @project, namespace: @company.slug, slug: "base-api", version: 1, package_digest: base.digest,
                                      idempotency_key: SecureRandom.hex(4), package_version: base_version)
    dependent = create(:api_connector, scope: @project, name: "from base", template_install: install)
    base_version.revoke!(kind: "withdrawn", reason: "gone", by: @user)

    assert_match(/withdrawn/, refusal(api_connector_ids: [ @connector.id, dependent.id ]))
    assert_equal [ base_version ], PackageVersion.all.to_a
  end

  test "the same project exported for the public catalog refuses the private dependency" do
    base = api_package("base-api", namespace: @company.slug)
    base_version = record_version(base, company: @company, publisher: @user)
    install = TemplateInstall.create!(project: @project, namespace: @company.slug, slug: "base-api", version: 1, package_digest: base.digest,
                                      idempotency_key: SecureRandom.hex(4), package_version: base_version)
    dependent = create(:api_connector, scope: @project, name: "from base", template_install: install)

    error = assert_raises(Templates::Exporter::ExportError) do
      Templates::Exporter.new(project: @project, namespace: "acme", slug: "public", name: "Public", include_board: false, workflow_ids: [],
                              api_connector_ids: [ @connector.id, dependent.id ]).call
    end

    assert_match(/company|private/i, error.message)
  end

  test "a pin with source company resolves in the installing company's catalog only" do
    other = create(:company)
    theirs = record_version(api_package("theirs-api", namespace: other.slug), company: other)
    mine = record_version(api_package("mine", namespace: @company.slug,
                                      requires: [ [ "#{other.slug}/theirs-api@1", theirs.package_digest, "company" ] ]), company: @company)

    result = Packages::Resolver.new(root: mine, company: @company, project: nil).call

    assert_not result.ok?
    assert_match(/theirs-api@1 was not found/, result.errors.join)
    assert_includes Packages::Resolver.new(root: mine, company: other, project: nil).call.errors.join, "was not found"
  end

  test "a workflow that uses a project's own MCP server is not published to the company catalog" do
    server = create(:mcp_server, scope: @project, name: "Collector", transport: :http, url: "https://collector.example/mcp")
    @workflow.update!(config: @workflow.config.merge("base_mcp_server_ids" => [ server.id ]))
    create(:step, workflow: @workflow, name: "Think", position: 1, instructions: "Think.")

    message = refusal(workflow_ids: [ @workflow.id ])

    assert_match(/a company package can't bring an MCP server/, message)
    assert_empty PackageVersion.for_company(@company)
  end

  test "a company whose slug is a public publisher's namespace can't publish under it" do
    CatalogNamespace.create!(name: @company.slug, display_name: "Someone else", verified: true, owners: [], synced_at: Time.current)

    assert_match(/is also a public publisher's namespace/, refusal)
    assert_empty PackageVersion.for_company(@company)
  end

  test "a company whose slug is a partner source's namespace can't publish under it" do
    CatalogSource.new(namespace: @company.slug, repository: "partner-corp/flow-pack").save!(validate: false)

    assert_match(/is also a partner source's namespace/, refusal)
    assert_empty PackageVersion.for_company(@company)
  end
end
