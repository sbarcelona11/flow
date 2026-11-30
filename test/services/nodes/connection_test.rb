# frozen_string_literal: true

require "test_helper"

class Nodes::ConnectionTest < ActiveSupport::TestCase
  TOKEN_URL = "https://auth.example.com/token"

  setup do
    resolve_hosts_publicly!
    @project = create(:project, :standalone)
    @admin = @project.owner
  end

  def manifest(connection: "CRM", transport: "rest", slug: "crm-read")
    Modules::Manifest.from_hash("kind" => "block", "namespace" => "acme", "slug" => slug, "version" => 1, "label" => "CRM read",
                                "executor" => "action", "uses" => { "transport" => transport, "connection" => connection, "operation" => "list" },
                                "ports" => { "in" => {}, "out" => {} })
  end

  def oauth_connector(name: "CRM", **overrides)
    config = { "flow" => "authorization_code", "token_url" => TOKEN_URL, "authorization_url" => "https://auth.example.com/authorize",
               "client_id_item" => "#{name}_ID", "client_secret_item" => "#{name}_SECRET" }
    create(:api_connector, scope: @project, name: name, auth_type: "oauth2", auth_config: config, **overrides)
  end

  def create_items(name)
    create(:config_item, name: "#{name}_ID", value: "cid", scope: @project)
    create(:config_item, :secret, name: "#{name}_SECRET", value: "secret-value", scope: @project)
  end

  def connect!(connector)
    cred = OauthCredential.new(owner: @project, api_connector: connector, provider: OauthCredential::CONNECTOR_PROVIDER,
                               grant_type: "authorization_code", resource: "https://api.example.com", status: :active, expires_at: 1.hour.from_now)
    cred.access_token = "at-0"
    cred.refresh_token = "rt-0"
    cred.save!
  end

  def state_of(name, user: @admin) = Nodes::Connection.for(@project, manifest(connection: name), user: user)

  test "each state is reported" do
    review = oauth_connector(name: "REVIEW", reviewed_at: nil, enabled: false)
    create_items("REVIEW")
    oauth_connector(name: "SECRET")
    oauth_connector(name: "OPEN")
    create_items("OPEN")
    shut = oauth_connector(name: "SHUT")
    create_items("SHUT")
    connect!(shut)
    done = oauth_connector(name: "DONE")
    create_items("DONE")
    connect!(done)

    assert_equal "waiting_review", state_of("REVIEW")[:state]
    assert_equal "needs_secret", state_of("SECRET")[:state]
    assert_equal "needs_connection", state_of("OPEN")[:state]
    assert_equal "connected", state_of("DONE")[:state]
    shut.update!(enabled: false)
    assert_equal "waiting_review", state_of("SHUT")[:state]
    assert_equal [ review.id, "REVIEW" ], state_of("REVIEW").values_at(:connector_id, :connector_name)
  end

  test "an OAuth client item with no value is a missing secret" do
    oauth_connector(name: "BLANK")
    create(:config_item, name: "BLANK_ID", value: "cid", scope: @project)
    create(:config_item, :secret, name: "BLANK_SECRET", value: "secret-value", scope: @project)
    ConfigItem.for_project(@project).find_by!(name: "BLANK_SECRET").update_columns(value: nil, encrypted_value: nil)

    assert_equal "needs_secret", state_of("BLANK")[:state]
  end

  test "another project's Config Item does not satisfy a secret name" do
    create(:api_connector, :bearer, scope: @project, name: "CRM")
    create(:config_item, :secret, name: "EXAMPLE_TOKEN", value: "tok", scope: create(:project, :standalone))

    assert_equal "needs_secret", state_of("CRM")[:state]
  end

  test "a secret name with no Config Item is a missing secret" do
    create(:api_connector, :bearer, scope: @project, name: "CRM")

    assert_equal "needs_secret", state_of("CRM")[:state]

    create(:config_item, :secret, name: "EXAMPLE_TOKEN", value: "tok", scope: @project)

    assert_equal "connected", state_of("CRM")[:state]
  end

  test "a bound connection wins over the name and a block without REST has none" do
    other = create(:api_connector, scope: @project, name: "Other")
    create(:module_definition, kind: "block", scope: @project, namespace: "acme", slug: "crm-read",
                               manifest: manifest.to_h, bound_connection: other)
    create(:api_connector, scope: @project, name: "CRM")

    assert_equal other.id, state_of("CRM")[:connector_id]
    assert_nil Nodes::Connection.for(@project, manifest(transport: "mcp"), user: @admin)
    assert_nil Nodes::Connection.for(@project, manifest(connection: "Missing-name", slug: "unbound"), user: @admin)
  end

  test "an archived connector that is still enabled is not ready" do
    bound = oauth_connector(name: "ARCHIVED")
    create_items("ARCHIVED")
    connect!(bound)
    create(:module_definition, kind: "block", scope: @project, namespace: "acme", slug: "crm-read", manifest: manifest.to_h, bound_connection: bound)
    bound.update_columns(archived_at: Time.current)

    assert_predicate bound.reload, :enabled?
    assert_equal "waiting_review", state_of("CRM")[:state]
  end

  test "a connector bound from another project is not read" do
    foreign = create(:api_connector, scope: create(:project, :standalone), name: "Foreign")
    definition = create(:module_definition, kind: "block", scope: @project, namespace: "acme", slug: "crm-read", manifest: manifest.to_h)
    definition.update_columns(bound_connection_type: "ApiConnector", bound_connection_id: foreign.id)

    assert_nil state_of("CRM")
  end

  test "another project's connector of the same name is not read" do
    create(:api_connector, scope: create(:project, :standalone), name: "CRM")

    assert_nil state_of("CRM")
  end

  test "only people who may connect get a path" do
    connector = oauth_connector
    create_items("CRM")
    viewer = create(:user, :onboarding_completed, company: @project.company, membership_role: "viewer")
    @project.add_collaborator(viewer)

    assert_equal "/oauth/api_connectors/#{connector.id}/connect", state_of("CRM")[:connect_path]
    assert_nil state_of("CRM", user: viewer)[:connect_path]
    assert_nil state_of("CRM", user: nil)[:connect_path]
    assert_equal "needs_connection", state_of("CRM", user: viewer)[:state]
    connect!(connector)
    assert_nil state_of("CRM")[:connect_path]
  end
end
