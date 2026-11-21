# frozen_string_literal: true

# An action call a retry would send again, as the resend confirmation lists it.
# `params[:step_runs]` is the run's step runs keyed by id.
class ResendableActionResource < ApplicationResource
  typelize_from ActionCall

  typelize step_run_id: :number, step_id: "number | null", step_name: "string | null", target_label: :string,
           effect: :string, outcome: "string | null"
  attributes :step_run_id, :effect, :outcome

  attribute :step_id do |call|
    params[:step_runs][call.step_run_id]&.step_id
  end

  attribute :step_name do |call|
    params[:step_runs][call.step_run_id]&.step&.name
  end

  attribute :target_label do |call|
    call.target_label
  end
end
