# frozen_string_literal: true

module Oauth
  ClientSpec = Data.define(:client_id, :client_secret, :token_endpoint, :token_auth, :trusted_hosts)
end
