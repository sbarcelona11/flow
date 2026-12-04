# frozen_string_literal: true

class RecentRunResource < ApplicationResource
  typelize_from WorkflowRun

  attributes :id, :state, :created_at

  typelize :boolean
  attribute :draft_test do |run|
    run.workflow_id != params[:live_workflow_id]
  end
end
