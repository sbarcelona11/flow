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

    assert_equal [ { host: "api.billing.example.com", connector: "Billing", new_to_project: true } ], result.hosts
    assert_equal [ { name: "BILLING_TOKEN", host: "api.billing.example.com", connector: "Billing", binding: nil } ], result.secrets
    assert_equal [ { connector: "Billing", label: "POST /v1/items", effect: "write", package: "acme/billing@1" },
                   { connector: "Billing", label: "GET /v1/items", effect: "read", package: "acme/billing@1" } ], result.operations
    assert_equal %w[write read], result.operations_by_effect.keys
    assert_equal [ { ref: "acme/list-items@1", kind: "block", label: "List items", effect: "read" } ], result.modules
    assert_equal "community", result.trust
  end

  test "a host the project already calls is not new, and the name map shows installed names" do
    create(:api_connector, scope: @project, name: "Old billing", base_url: "https://api.billing.example.com/v2")

    result = summary(name_map: { "acme/billing" => { "billing" => "Billing (acme)" } })

    assert_equal [ { host: "api.billing.example.com", connector: "Billing (acme)", new_to_project: false } ], result.hosts
    assert_equal "Billing (acme)", result.secrets.sole[:connector]
  end

  test "trust follows the source: a company package, a verified publisher and the community" do
    company_version = record_version(api_package("ledger", namespace: @project.company.slug), company: @project.company)
    CatalogNamespace.create!(name: "verified-co", display_name: "Verified Co", synced_at: Time.current, verified: true)
    verified = api_package("tools", namespace: "verified-co")

    assert_equal "company", summary(packages: [ { version: company_version, package: company_version.to_package } ]).trust
    assert_equal "verified", summary(packages: [ { version: record_version(verified), package: verified } ]).trust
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
