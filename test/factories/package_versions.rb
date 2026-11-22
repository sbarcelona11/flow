# frozen_string_literal: true

FactoryBot.define do
  factory :package_version do
    namespace { "acme" }
    sequence(:slug) { |n| "package-#{n}" }
    version { 1 }
    kind { "workflow" }
    name { "Package" }
    package_digest { SecureRandom.hex(32) }
    commit_sha { SecureRandom.hex(20) }

    trait :company do
      company { association :company, strategy: :create }
      commit_sha { nil }
    end
  end
end
