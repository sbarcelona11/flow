# frozen_string_literal: true

require "test_helper"

class Packages::PermissionsTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
    @api = api_package("billing", host: "api.billing.example.com", secret: "BILLING_TOKEN", connector: "Billing",
                                  modules: { "modules/block/list-items@1.json" => block_manifest("acme", "list-items", connection: "Billing", operation: "list_items") })
    @version = record_version(@api)
  end

  def summary(name_map: {}, bindings: {}, packages: [ { version: @version, package: @api } ])
    Packages::Permissions.for(packages, name_map: name_map, project: @project, bindings: bindings)
  end

  test "it lists every host, which secret goes to which host, the operations by effect and the modules" do
    result = summary

    assert_equal [ { host: "api.billing.example.com", connector: "Billing", auth_type: "bearer", auth_host: false, result_host: false, new_to_project: true } ], result.hosts
    assert_equal [ { name: "BILLING_TOKEN", host: "api.billing.example.com", connector: "Billing", binding: nil } ], result.secrets
    assert_equal [ { connector: "Billing", label: "POST /v1/items", effect: "write", cost_cents: nil, package: "acme/billing@1" },
                   { connector: "Billing", label: "GET /v1/items", effect: "read", cost_cents: nil, package: "acme/billing@1" } ], result.operations
    assert_equal %w[write read], result.operations_by_effect.keys
    assert_equal [ { ref: "acme/list-items@1", kind: "block", label: "List items", effect: "read", composite: false } ], result.modules
    assert_equal "community", result.trust
    assert_equal [ { ref: "acme/billing@1", digest: @version.package_digest, trust: "community", publisher: "acme", dependency: false } ],
                 result.packages
  end

  test "a host the project already calls is not new, and the name map shows installed names" do
    create(:api_connector, scope: @project, name: "Old billing", base_url: "https://api.billing.example.com/v2")

    result = summary(name_map: { "acme/billing" => { "billing" => "Billing (acme)" } })

    assert_equal [ { host: "api.billing.example.com", connector: "Billing (acme)", auth_type: "bearer", auth_host: false, result_host: false, new_to_project: false } ], result.hosts
    assert_equal "Billing (acme)", result.secrets.sole[:connector]
  end

  test "a host an operation fetches its result from is listed as a result host, new to the project" do
    create(:api_connector, scope: @project, name: "Old files", base_url: "https://known-cdn.example.com/v2")
    api = api_package("acme", host: "api.acme.example.com", connector: "Acme")
    api.definition["api_connectors"].first["operations"].last["async"] = {
      "handle" => { "body_path" => "id" },
      "status" => { "path" => "/jobs/{handle}", "state_path" => "status", "done_values" => [ "succeeded" ], "failed_values" => [ "failed" ] },
      "result" => { "result_url_path" => "output.url", "content_types" => [ "image/png" ] },
      "result_hosts" => [ "Files.Acme-CDN.com", "known-cdn.example.com", "files.acme-cdn.com" ], "deadline_seconds" => 900
    }

    result = summary(packages: [ { version: @version, package: api } ])

    assert_equal [ { host: "api.acme.example.com", connector: "Acme", auth_type: "none", auth_host: false, result_host: false, new_to_project: true },
                   { host: "files.acme-cdn.com", connector: "Acme", auth_host: false, result_host: true, new_to_project: true },
                   { host: "known-cdn.example.com", connector: "Acme", auth_host: false, result_host: true, new_to_project: false } ], result.hosts
  end

  def oauth_summary(**config)
    api = api_package("crm", host: "api.crm.example.com", connector: "Crm")
    api.definition["api_connectors"].first.merge!(
      "auth_type" => "oauth2",
      "auth_config" => { "flow" => "authorization_code", "token_url" => "https://auth.crm.example.com/token",
                         "authorization_url" => "https://login.crm.example.com/authorize", "scopes" => %w[contacts.read contacts.write],
                         "client_id_item" => "CRM_CLIENT_ID", "client_secret_item" => "CRM_CLIENT_SECRET" }.merge(config.stringify_keys)
    )
    summary(packages: [ { version: @version, package: api } ])
  end

  test "an oauth2 connector lists its token and authorization hosts with the scopes" do
    result = oauth_summary

    assert_equal [ { host: "api.crm.example.com", connector: "Crm", auth_type: "oauth2", auth_host: false, result_host: false, new_to_project: true },
                   { host: "auth.crm.example.com", connector: "Crm", auth_host: true, scopes: %w[contacts.read contacts.write], result_host: false,
                     new_to_project: true },
                   { host: "login.crm.example.com", connector: "Crm", auth_host: true, scopes: %w[contacts.read contacts.write], result_host: false,
                     new_to_project: true } ], result.hosts
  end

  test "a token and authorization server on one host, or none for client credentials, are listed once" do
    same = oauth_summary(authorization_url: "https://auth.crm.example.com/authorize")
    credentials = oauth_summary(flow: "client_credentials", authorization_url: nil, extra_authorize_params: nil, scopes: [])

    assert_equal %w[api.crm.example.com auth.crm.example.com], same.hosts.map { |row| row[:host] }
    assert_equal [ "auth.crm.example.com" ], credentials.hosts.select { |row| row[:auth_host] }.map { |row| row[:host] }
    assert_equal [ [] ], credentials.hosts.select { |row| row[:auth_host] }.map { |row| row[:scopes] }
  end

  test "its client items are shown going to the token host" do
    result = oauth_summary

    assert_equal [ { name: "CRM_CLIENT_ID", host: "auth.crm.example.com", connector: "Crm", binding: nil },
                   { name: "CRM_CLIENT_SECRET", host: "auth.crm.example.com", connector: "Crm", binding: nil } ], result.secrets
  end

  test "an operation priced per unit shows its unit cost and the argument that counts the units" do
    api = api_package("acme", host: "api.acme.example.com", connector: "Acme")
    operation = api.definition["api_connectors"].first["operations"].last
    operation.merge!("unit_cost_cents" => 10, "quantity_path" => "body.duration_seconds")

    row = summary(packages: [ { version: @version, package: api } ]).operations.find { |entry| entry[:label].include?(operation["path"]) }

    assert_equal [ 10, "body.duration_seconds" ], row.values_at(:unit_cost_cents, :quantity_path)
  end

  test "an image-returning operation shows its file field" do
    api = api_package("acme", host: "api.acme.example.com", connector: "Acme")
    operation = api.definition["api_connectors"].first["operations"].last
    operation["response_files"] = [ { "data_path" => "candidates.0.content.parts.*.inlineData.data", "content_types" => %w[image/png image/jpeg image/webp],
                                      "ai_generated" => true } ]

    rows = summary(packages: [ { version: @version, package: api } ]).operations
    row = rows.find { |entry| entry[:label].include?(operation["path"]) }

    assert_equal({ content_types: %w[image/png image/jpeg image/webp], max_bytes: 20.megabytes, ai_generated: true }, row[:response_file])
    assert_not rows.excluding(row).any? { |entry| entry.key?(:response_file) }
  end

  test "trust and publisher follow the source: a company package, a verified publisher and the community" do
    member = create(:user, name: "Ada Lovelace")
    company_version = record_version(api_package("ledger", namespace: @project.company.slug), company: @project.company, publisher: member)
    CatalogNamespace.create!(name: "verified-co", display_name: "Verified Co", synced_at: Time.current, verified: true)
    verified = api_package("tools", namespace: "verified-co")

    company = summary(packages: [ { version: company_version, package: company_version.to_package } ])
    assert_equal [ "company", "Ada Lovelace" ], [ company.trust, company.packages.sole[:publisher] ]
    verified_summary = summary(packages: [ { version: record_version(verified), package: verified } ])
    assert_equal [ "verified", "Verified Co" ], [ verified_summary.trust, verified_summary.packages.sole[:publisher] ]
  end

  test "an operation's cost and a composite block are shown, and the cost is in the digest" do
    composite = { "kind" => "block", "format_version" => 1, "namespace" => "acme", "slug" => "digest", "version" => 1, "label" => "Digest",
                  "executor" => "composite", "ports" => { "in" => {}, "out" => { "items" => { "step" => "fetch", "output" => "items.json" } } },
                  "graph" => { "steps" => [ { "key" => "fetch", "kind" => "action", "name" => "Fetch",
                                              "kind_config" => { "target" => "rest_operation", "api_connector" => "billing", "api_operation" => "list_items",
                                                                 "effect" => "read", "output_name" => "items.json" } } ] } }
    api = api_package("billing", host: "api.billing.example.com", secret: "BILLING_TOKEN", connector: "Billing",
                                 modules: { "modules/block/digest@1.json" => composite })
    api.definition["api_connectors"].first["operations"].first["cost_cents"] = 25

    result = summary(packages: [ { version: @version, package: api } ])

    assert_equal 25, result.operations.find { |operation| operation[:label] == "GET /v1/items" }[:cost_cents]
    assert result.modules.sole[:composite]
    assert_not_equal summary.digest, result.digest
  end

  test "the digest changes when what the person would allow changes" do
    base = summary.digest

    assert_equal base, summary.digest
    assert_not_equal base, summary(bindings: { "BILLING_TOKEN" => { kind: "value" } }).digest
    assert_not_equal base, summary(name_map: { "acme/billing" => { "billing" => "Billing (2)" } }).digest
    other = api_package("billing", host: "api.elsewhere.example.com", secret: "BILLING_TOKEN", connector: "Billing")
    assert_not_equal base, summary(packages: [ { version: @version, package: other } ]).digest
  end
end
