# frozen_string_literal: true

require "test_helper"

class Rest::OauthSettingsTest < ActiveSupport::TestCase
  setup do
    resolve_hosts_publicly!
    @project = create(:project, :standalone)
    @id_item = create(:config_item, name: "CRM_CLIENT_ID", value: "cid-1", scope: @project)
    @secret_item = create(:config_item, :secret, name: "CRM_CLIENT_SECRET", value: "shh-1", scope: @project)
    @connector = create(:api_connector, scope: @project, auth_type: "oauth2", auth_config: {
      "flow" => "authorization_code", "token_url" => "https://auth.example.com/token",
      "authorization_url" => "https://auth.example.com/authorize", "scopes" => %w[a b], "scope_separator" => ",",
      "client_id_item" => "CRM_CLIENT_ID", "client_secret_item" => "CRM_CLIENT_SECRET", "token_auth" => "basic",
      "extra_authorize_params" => { "audience" => "crm" }
    })
  end

  test "client_spec reads the client items live" do
    spec = Rest::OauthSettings.new(@connector).client_spec

    assert_equal [ "cid-1", "shh-1", "https://auth.example.com/token", "basic", [] ],
                 [ spec.client_id, spec.client_secret, spec.token_endpoint, spec.token_auth, spec.trusted_hosts ]

    @id_item.update!(value: "cid-2")

    assert_equal "cid-2", Rest::OauthSettings.new(@connector).client_spec.client_id
  end

  test "a missing client id item raises MissingClient naming the item" do
    @id_item.destroy!

    error = assert_raises(Rest::OauthSettings::MissingClient) { Rest::OauthSettings.new(@connector).client_spec }

    assert_equal "Add a value to CRM_CLIENT_ID in Secrets & Variables before connecting #{@connector.name}.", error.message
  end

  test "scope_param joins with the separator" do
    settings = Rest::OauthSettings.new(@connector)

    assert_equal "a,b", settings.scope_param
    assert_equal [ "authorization_code", "https://auth.example.com/authorize", { "audience" => "crm" } ],
                 [ settings.flow, settings.authorization_url, settings.extra_authorize_params ]
    assert_equal %w[CRM_CLIENT_ID CRM_CLIENT_SECRET], settings.item_names
  end

  test "identity_digest changes with the full token URL, the secret item and the token auth" do
    before = Rest::OauthSettings.new(@connector).identity_digest

    { "token_url" => "https://auth.example.com/other/token", "client_secret_item" => "OTHER_SECRET", "token_auth" => "body" }.each do |key, value|
      changed = @connector.dup.tap { |c| c.auth_config = @connector.auth_config.merge(key => value) }

      assert_not_equal before, Rest::OauthSettings.new(changed).identity_digest, key
    end
  end

  test "identity_digest changes with the OAuth identity" do
    before = Rest::OauthSettings.new(@connector).identity_digest
    @connector.auth_config = @connector.auth_config.merge("scopes" => %w[a])

    assert_not_equal before, Rest::OauthSettings.new(@connector).identity_digest
  end
end
