# frozen_string_literal: true

class ApiOperationResource < ApplicationResource
  preserve_keys :input_schema, :async_config, :pagination_config, :response_files

  attributes :id, :name, :path, :summary, :description, :effect, :enabled

  typelize cost_cents: "number | null", unit_cost_cents: "number | null", quantity_path: "string | null"
  attributes :cost_cents, :unit_cost_cents, :quantity_path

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

  typelize "Record<string, unknown> | null"
  attribute :pagination_config do |operation|
    DeepKeyCamelizer.verbatim(operation.pagination_config) if operation.paginated?
  end

  typelize "Record<string, unknown>[] | null"
  attribute :response_files do |operation|
    operation.response_files.map { |entry| DeepKeyCamelizer.verbatim(entry) } if operation.response_file?
  end

  typelize "{ contentTypes: string[]; maxBytes: number; aiGenerated: boolean } | null"
  attribute :response_file do |operation|
    operation.response_file_summary
  end

  typelize "{ deadlineSeconds: number | null; resultHosts: string[]; resultKind: 'inline' | 'file'; contentTypes: string[] } | null"
  attribute :async do |operation|
    operation.async_summary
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
