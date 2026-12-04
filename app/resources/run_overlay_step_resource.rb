# frozen_string_literal: true

class RunOverlayStepResource < ApplicationResource
  typelize :number
  attribute :id, &:id

  typelize "number | null"
  attribute :canvas_step_id do |sr|
    params[:canvas_step_ids][sr.id]
  end

  typelize :string
  attribute :step_name do |sr|
    sr.step.name
  end

  typelize "'pending' | 'running' | 'waiting_input' | 'suspended' | 'completed' | 'failed' | 'skipped' | 'cancelled'"
  attribute :state do |sr|
    sr.state.to_s
  end

  typelize "string | null"
  attribute :error_message, &:error_message

  typelize "string[] | null"
  attribute :awaited_reviewers do |sr|
    params[:reviewer_names][sr.id]
  end

  typelize "string | null"
  attribute :started_at, &:started_at

  typelize "string | null"
  attribute :completed_at, &:completed_at
end
