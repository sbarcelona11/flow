# frozen_string_literal: true

FactoryBot.define do
  factory :catalog_source do
    sequence(:namespace) { |n| "partner-#{n}" }
    repository { "acme-corp/flow-pack" }
  end
end
