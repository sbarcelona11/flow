# frozen_string_literal: true

module Rest
  class OauthSettings
    class MissingClient < StandardError; end

    def initialize(connector)
      @connector = connector
      @config = connector.auth_config.is_a?(Hash) ? connector.auth_config : {}
    end

    def flow = @config["flow"]
    def token_url = @config["token_url"]
    def authorization_url = @config["authorization_url"]
    def extra_authorize_params = @config["extra_authorize_params"].is_a?(Hash) ? @config["extra_authorize_params"] : {}
    def item_names = @config.values_at("client_id_item", "client_secret_item").compact

    def scope_param
      scopes = Array(@config["scopes"])
      scopes.join(@config["scope_separator"] || " ") if scopes.any?
    end

    def client_spec
      Oauth::ClientSpec.new(client_id: item_value("client_id_item"), client_secret: item_value("client_secret_item"),
                            token_endpoint: token_url, token_auth: @config["token_auth"] || "body", trusted_hosts: [])
    end

    def identity_digest
      binding = Packages::ConnectorRules.oauth_binding(@connector.auth_type, @config, @connector.base_url)
      Digest::SHA256.hexdigest(binding&.merge("token_url" => token_url).to_json)
    end

    private

    def item_value(key)
      name = @config[key]
      return if name.blank?

      ConfigItems::ReferenceResolver.new(project: @connector.scope).resolve("config_item:#{name}").first
    rescue ConfigItems::ReferenceResolver::Missing
      raise MissingClient, "Add a value to #{name} in Secrets & Variables before connecting #{@connector.name}."
    end
  end
end
