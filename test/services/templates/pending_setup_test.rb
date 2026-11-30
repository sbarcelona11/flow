# frozen_string_literal: true

require "test_helper"

class Templates::PendingSetupTest < ActiveSupport::TestCase
  include CompositeHelper

  setup do
    build_composite_project
    resolve_hosts_publicly!
    @install = install!(company_package("crm", version: 1))
  end

  def oauth_connector(name, flow:, install: @install)
    config = { "flow" => flow, "token_url" => "https://auth.example.com/token", "client_id_item" => "CRM_CLIENT_ID",
               "client_secret_item" => "CRM_CLIENT_SECRET" }
    config["authorization_url"] = "https://auth.example.com/authorize" if flow == "authorization_code"
    create(:api_connector, scope: @project, name: name, auth_type: "oauth2", base_url: "https://api.example.com/v1",
                           auth_config: config, template_install_id: install&.id)
  end

  def connect_item(connector)
    @install.setup_items.create!(kind: "connect", ref: "connect:#{connector.id}", detail: { "connector_id" => connector.id, "name" => connector.name })
  end

  def pending = Templates::PendingSetup.new(@install, user: @user).call

  test "an install with nothing left to do has nothing pending" do
    assert_equal [ 0, [] ], [ pending.count, pending.connectors ]
  end

  test "an unconnected connector counts once" do
    connector = oauth_connector("Crm API", flow: "authorization_code")
    connect_item(connector)

    assert_equal [ 1, [ connector ] ], [ pending.count, pending.connectors ]
  end

  test "only the connectors of open connect items are listed" do
    connector = oauth_connector("Crm API", flow: "authorization_code")
    elsewhere = oauth_connector("Elsewhere API", flow: "authorization_code", install: nil)
    connect_item(connector)
    connect_item(elsewhere).update!(status: "dismissed")
    @install.setup_items.create!(kind: "secret", ref: "secret:X", detail: { "name" => "X" })

    assert_equal [ 2, [ connector ] ], [ pending.count, pending.connectors ]
  end

  test "a connected OAuth 2.0 connector is not pending" do
    connector = oauth_connector("Crm API", flow: "authorization_code")
    cred = OauthCredential.new(owner: @project, api_connector: connector, provider: OauthCredential::CONNECTOR_PROVIDER,
                               grant_type: "authorization_code", resource: "https://api.example.com", status: :active, expires_at: 1.hour.from_now)
    cred.access_token = "at-0"
    cred.refresh_token = "rt-0"
    cred.save!
    connect_item(connector)

    assert_equal [ 0, [] ], [ pending.count, pending.connectors ]
  end
end
