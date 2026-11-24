# frozen_string_literal: true

# Never carries the URL or the token: the URL exists once, in the response that created the link.
class AssetLinkResource < ApplicationResource
  attributes :id, :purpose, :fetch_count

  typelize :string
  attribute :expires_at do |link|
    link.expires_at.iso8601
  end

  typelize :string
  attribute :created_at do |link|
    link.created_at.iso8601
  end

  typelize "string | null"
  attribute :last_fetched_at do |link|
    link.last_fetched_at&.iso8601
  end

  typelize :string
  attribute :created_by_name do |link|
    link.created_by&.name || User::DELETED_DISPLAY_NAME
  end
end
