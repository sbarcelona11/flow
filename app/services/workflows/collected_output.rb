# frozen_string_literal: true

module Workflows
  # What a Run a workflow step hands back to its own run: the files the step's `collect` list names, as files of the
  # parent run produced by the step. The bytes are copied by the storage (an S3 object copy, never read into the app),
  # because a stored object is deleted with the asset that points at it and a shared one would lose its bytes with
  # whichever run is deleted first.
  module CollectedOutput
    Missing = Class.new(StandardError)

    module_function

    def single!(step_run, child_run)
      config = step_run.step.kind_config.to_h
      body = child_run.workflow.name
      Array(config["collect"]).each do |entry|
        source = source_asset(child_run, entry)
        raise Missing, "#{body} finished without #{entry['output_name']}." unless source

        copy!(step_run, source, "#{config['output_name']}/#{entry['output_name']}")
      end
    end

    def source_asset(child_run, entry)
      step_run_ids = child_run.step_runs.where(step_id: entry["step_key"].to_i, state: "completed").pluck(:id)
      child_run.workflow_run_assets.where(produced_by_step_run_id: step_run_ids, name: entry["output_name"]).order(:id).last
    end

    def copy!(step_run, source, name)
      run = step_run.workflow_run
      asset = run.workflow_run_assets.new(
        name: name, produced_by_step_run: step_run, content_type: source.content_type, file_size: source.file_size,
        provenance: source.provenance, s3_key: "workflow_runs/#{run.id}/steps/#{step_run.id}/#{name}"
      )
      asset.file_attacher.attach(source.file)
      asset.save!
    end

    private_class_method :source_asset, :copy!
  end
end
