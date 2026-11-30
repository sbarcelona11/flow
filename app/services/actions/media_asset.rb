# frozen_string_literal: true

module Actions
  # Stores a downloaded file as the step's output asset. Not OutputWriter: that one stays at 10 MB and Hash/Array/String.
  module MediaAsset
    module_function

    def image_name_error(name)
      return if Packages::ResponseFileRules::IMAGE_EXTENSIONS.include?(File.extname(name.to_s).downcase)

      *first, last = Packages::ResponseFileRules.accepted_extensions([ { "content_types" => Packages::ResponseFileRules::CONTENT_TYPES.keys } ])
      "This step would save its image as #{name}. Rename the output to end in #{first.join(', ')} or #{last}."
    end

    def write!(step_run:, name:, file_result:)
      workflow_run = step_run.workflow_run
      file_result.io.rewind
      workflow_run.workflow_run_assets.create!(
        name: name,
        produced_by_step_run: step_run,
        content_type: file_result.content_type,
        file_size: file_result.bytes,
        provenance: file_result.provenance,
        s3_key: "workflow_runs/#{workflow_run.id}/steps/#{step_run.id}/#{name}",
        file: file_result.io
      )
    end
  end
end
