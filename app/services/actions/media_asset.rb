# frozen_string_literal: true

module Actions
  # Stores a downloaded file as the step's output asset. Not OutputWriter: that one stays at 10 MB and Hash/Array/String.
  module MediaAsset
    module_function

    def write!(step_run:, name:, file_result:)
      workflow_run = step_run.workflow_run
      file_result.io.rewind
      workflow_run.workflow_run_assets.create!(
        name: name,
        produced_by_step_run: step_run,
        content_type: file_result.content_type,
        file_size: file_result.bytes,
        s3_key: "workflow_runs/#{workflow_run.id}/steps/#{step_run.id}/#{name}",
        file: file_result.io
      )
    end
  end
end
