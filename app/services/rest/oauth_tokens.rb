# frozen_string_literal: true

module Rest
  module OauthTokens
    class NotConnected < StandardError; end
    class TokenUnavailable < StandardError; end

    module_function

    def access_token(connector, skew: Oauth::TokenService::REFRESH_SKEW)
      if OauthSettings.new(connector).flow == "client_credentials"
        client_credentials_token(connector, skew)
      else
        authorization_code_token(connector, skew)
      end
    end

    def refresh_after_rejection!(connector, rejected_token)
      if OauthSettings.new(connector).flow == "client_credentials"
        cred = client_credentials_row(connector)
        outcome = cred.with_refresh_lease { fetch_client_credentials!(cred, connector) if cred.access_token == rejected_token }
        cred.await_refresh if outcome == :busy
        cred.access_token.presence || raise(unavailable(connector))
      else
        cred = connected_credential(connector)
        outcome = cred.with_refresh_lease { renew_authorization_code!(cred) if cred.access_token == rejected_token }
        cred.await_refresh if outcome == :busy
        cred.access_token.presence || raise(not_connected(connector))
      end
    rescue Encryptable::DecryptionError
      raise not_connected(connector)
    end

    def exchange_code!(connector, code:, code_verifier:, connected_by:)
      params = { grant_type: "authorization_code", code: code, redirect_uri: Oauth::Callback.redirect_uri,
                 code_verifier: code_verifier }
      response = Oauth::TokenService.post_token!(OauthSettings.new(connector).client_spec, params)
      cred = row_for(connector, "authorization_code")
      cred.connected_by = connected_by
      cred.apply_token_response!(response)
      cred
    end

    def refresh_grant(cred)
      connector = cred.api_connector
      raise "connector is not available" unless connector.connectable?

      Oauth::TokenService.post_token!(OauthSettings.new(connector).client_spec,
                                      { grant_type: "refresh_token", refresh_token: cred.refresh_token })
    end

    def verify_client_credentials!(connector)
      settings = OauthSettings.new(connector)
      params = { grant_type: "client_credentials" }
      params[:scope] = settings.scope_param if settings.scope_param
      response = Oauth::TokenService.post_token!(settings.client_spec, params)
      cred = client_credentials_row(connector)
      cred.with_refresh_lease { cred.apply_token_response!(response) }
    rescue Oauth::TokenExchangeError, OauthSettings::MissingClient => e
      raise unavailable(connector, e.message)
    end

    def status(connector, **preloaded)
      return unless connector.auth_type == "oauth2"

      flow = OauthSettings.new(connector).flow
      cred = preloaded.key?(:credential) ? preloaded[:credential] : OauthCredential.current_for_connector(connector)
      cred = nil if cred && !credential_matches?(cred, connector, flow)
      { state: state_of(cred, flow), flow: flow, connected_by: connected_by_of(cred),
        connected_at: cred&.created_at, expires_at: cred&.expires_at, last_error: cred&.refresh_error }
    end

    def connected_by_of(cred)
      return unless cred

      user = cred.connected_by
      { id: user&.id, name: user&.name || User::DELETED_DISPLAY_NAME }
    end

    def needs_connection?(connector)
      info = status(connector)
      !info.nil? && info[:flow] == "authorization_code" && info[:state] != "connected"
    end

    def authorization_code_token(connector, skew)
      cred = connected_credential(connector)
      Oauth::TokenService.fresh(cred, skew: skew)
    rescue Oauth::ReauthRequired, Encryptable::DecryptionError
      raise not_connected(connector)
    end

    def connected_credential(connector)
      cred = OauthCredential.current_for_connector(connector)
      raise not_connected(connector) if cred.nil? || cred.error? || !credential_matches?(cred, connector, "authorization_code")

      cred
    end

    def credential_matches?(cred, connector, flow)
      origin_matches = cred.resource.present? && MCPServer.origin_of(cred.resource) == MCPServer.origin_of(connector.base_url)
      flow == "client_credentials" ? cred.grant_type == OauthCredential::GRANT_CLIENT_CREDENTIALS : origin_matches && cred.grant_type != OauthCredential::GRANT_CLIENT_CREDENTIALS
    end

    def state_of(cred, flow)
      return flow == "client_credentials" ? "connected" : "not_connected" if cred.nil?
      return "error" if cred.error? || !cred.tokens_readable?
      return "error" if flow == "authorization_code" && cred.refresh_error.present? && cred.expired?(0.seconds)
      return "expired" if flow == "authorization_code" && cred.expired?(0.seconds) && !cred.refreshable?

      "connected"
    end

    def renew_authorization_code!(cred)
      unless cred.refreshable?
        cred.mark_refresh_error!("no refresh token — reconnect required")
        raise Oauth::ReauthRequired.new(cred)
      end

      Oauth::TokenService.refresh_leased!(cred)
    rescue Oauth::ReauthRequired
      raise not_connected(cred.api_connector)
    end

    def client_credentials_token(connector, skew)
      cred = client_credentials_row(connector)
      if cred.expired?(skew)
        outcome = cred.with_refresh_lease { fetch_client_credentials!(cred, connector) if cred.expired?(skew) }
        cred.await_refresh if outcome == :busy
      end
      cred.access_token.presence || raise(unavailable(connector))
    rescue Encryptable::DecryptionError
      raise unavailable(connector, "stored token unreadable")
    end

    def client_credentials_row(connector)
      row_for(connector, OauthCredential::GRANT_CLIENT_CREDENTIALS)
    end

    def row_for(connector, grant_type)
      attempts = 0
      begin
        OauthCredential.transaction(requires_new: true) do
          cred = OauthCredential.for_api_connector(connector).for_owner(connector.scope).first ||
                 OauthCredential.new(owner: connector.scope, api_connector: connector, provider: OauthCredential::CONNECTOR_PROVIDER)
          if cred.persisted? && cred.grant_type != grant_type
            cred.assign_attributes(access_token: nil, refresh_token: nil, expires_at: nil, status: :pending,
                                   refresh_error: nil, refresh_failure_count: 0)
          end
          cred.grant_type = grant_type
          cred.resource = MCPServer.origin_of(connector.base_url)
          cred.save! if cred.new_record? || cred.changed?
          cred
        end
      rescue ActiveRecord::RecordNotUnique
        retry if (attempts += 1) < 2
        raise
      end
    end

    def fetch_client_credentials!(cred, connector)
      raise unavailable(connector, "connector is not available") unless connector.connectable?

      settings = OauthSettings.new(connector)
      params = { grant_type: "client_credentials" }
      params[:scope] = settings.scope_param if settings.scope_param
      cred.apply_token_response!(Oauth::TokenService.post_token!(settings.client_spec, params))
    rescue Oauth::TokenExchangeError, OauthSettings::MissingClient => e
      cred.mark_refresh_error!(e.message)
      raise unavailable(connector, e.message)
    end

    def unavailable(connector, detail = nil)
      TokenUnavailable.new("#{connector.name} could not get a token#{" (#{detail})" if detail}. Check its client ID and secret.")
    end

    def not_connected(connector)
      NotConnected.new("#{connector.name} is not connected. Open it under Connectors and press Connect.")
    end
  end
end
