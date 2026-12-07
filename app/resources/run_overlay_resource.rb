# frozen_string_literal: true

class RunOverlayResource < ApplicationResource
  typelize "{ id: number; state: string; live: boolean; draftTest: boolean; workflowVersionNumbers: number[]; ranCurrentVersion: boolean | null }"
  attribute :run do |overlay|
    run = overlay.run
    { id: run.id, state: run.state, live: !run.ended?, draft_test: overlay.draft_test,
      workflow_version_numbers: overlay.step_runs.filter_map { |sr| sr.workflow_version&.number }.uniq.sort,
      ran_current_version: overlay.ran_current_version }
  end

  typelize "RunOverlayStep[]"
  attribute :step_runs do |overlay|
    RunOverlayStepResource.new(overlay.step_runs, params: { canvas_step_ids: overlay.canvas_step_ids,
                                                            reviewer_names: overlay.reviewer_names }).to_h
  end

  typelize "WorkflowRunAsset[]"
  attribute :assets do |overlay|
    WorkflowRunAssetResource.new(overlay.assets).to_h
  end

  typelize :string
  attribute :cable_stream, &:cable_stream
end
