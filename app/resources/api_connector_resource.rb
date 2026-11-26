# frozen_string_literal: true

class ApiConnectorResource < ApplicationResource
  preserve_keys :auth_config, :default_headers

  attributes :id, :name, :base_url, :description, :enabled, :archived_at

  typelize %w[none bearer api_key_header api_key_query basic oauth2]
  attribute :auth_type do |connector|
    connector.auth_type
  end

  typelize "Record<string, string | string[] | Record<string, string>>"
  attribute :auth_config do |connector|
    DeepKeyCamelizer.verbatim(connector.auth_config)
  end

  typelize "Record<string, string>"
  attribute :default_headers do |connector|
    DeepKeyCamelizer.verbatim(connector.default_headers)
  end

  typelize %w[web builder mcp package]
  attribute :origin do |connector|
    connector.origin
  end

  typelize %w[reviewed waiting rejected]
  attribute :review_state do |connector|
    connector.review_state
  end

  typelize :boolean
  attribute :package_revoked do |connector|
    connector.package_revoked?
  end

  typelize :number
  attribute :operations_count do |connector|
    (params[:operation_counts] || {}).fetch(connector.id) { connector.api_operations.size }
  end

  typelize "{ state: 'connected' | 'not_connected' | 'expired' | 'error', flow: 'authorization_code' | 'client_credentials', connectedBy: { id: number | null, name: string } | null, connectedAt: string | null, expiresAt: string | null, lastError: string | null } | null"
  attribute :oauth_connection do |connector|
    preloaded = params[:oauth_credentials]
    preloaded ? Rest::OauthTokens.status(connector, credential: preloaded[connector.id]) : Rest::OauthTokens.status(connector)
  end

  typelize :string
  attribute :review_digest do |connector|
    Authoring::Review.digest_for(connector)
  end
end
