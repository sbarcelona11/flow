# frozen_string_literal: true

FactoryBot.define do
  factory :action_job do
    step_run
    target_type { "rest_operation" }
    kind_config { {} }
    state { "queued" }
    deadline_at { 1.hour.from_now }
  end
end
