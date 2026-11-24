# frozen_string_literal: true

class ApiOperationResource < ApplicationResource
  preserve_keys :input_schema, :async_config

  attributes :id, :name, :path, :summary, :description, :effect, :enabled

  typelize cost_cents: "number | null"
  attributes :cost_cents

  typelize http_method: "'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE'"
  attributes :http_method

  typelize "Record<string, unknown>"
  attribute :input_schema do |operation|
    DeepKeyCamelizer.verbatim(operation.input_schema)
  end

  typelize "Record<string, unknown> | null"
  attribute :async_config do |operation|
    DeepKeyCamelizer.verbatim(operation.async_config) if operation.async?
  end

  typelize "{ deadlineSeconds: number | null; resultHosts: string[]; resultKind: 'inline' | 'file'; contentTypes: string[] } | null"
  attribute :async do |operation|
    next unless operation.async?

    config = operation.async_config
    { deadline_seconds: Packages::AsyncRules.deadline_seconds(config), result_hosts: operation.result_hosts,
      result_kind: config.dig("result", "result_url_path") ? "file" : "inline",
      content_types: Array(config.dig("result", "content_types")) }
  end

  typelize %w[web builder mcp package]
  attribute :origin do |operation|
    operation.origin
  end

  typelize %w[reviewed waiting rejected]
  attribute :review_state do |operation|
    operation.review_state
  end

  typelize %w[read write]
  attribute :minimum_effect do |operation|
    operation.minimum_effect
  end

  typelize :string
  attribute :review_digest do |operation|
    Authoring::Review.digest_for(operation)
  end
end
