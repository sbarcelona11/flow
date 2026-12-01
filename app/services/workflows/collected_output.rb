# frozen_string_literal: true

module Workflows
  # What a Run a workflow step hands back to its own run: the files the step's `collect` list names, as files of the
  # parent run produced by the step. The bytes are copied by the storage (an S3 object copy, never read into the app),
  # because a stored object is deleted with the asset that points at it and a shared one would lose its bytes with
  # whichever run is deleted first.
  #
  # Safe to run again: every source is found before anything is copied, a name the step already holds is skipped, and a
  # copy that fails takes the objects it stored with it.
  module CollectedOutput
    Missing = Class.new(StandardError)

    module_function

    def single!(step_run, child_run)
      config = step_run.step.kind_config.to_h
      sources = Array(config["collect"]).map do |entry|
        source = source_asset(child_run, entry)
        raise Missing, "#{child_run.workflow.name} finished without #{entry['output_name']}." unless source&.file

        [ "#{config['output_name']}/#{entry['output_name']}", source ]
      end
      copy_all!(step_run, sources)
    end

    # The cleanup sits inside the transaction block: it runs only for a failure that rolls the copies back. A failure of
    # the COMMIT itself has an unknown outcome, and deleting the objects then would leave committed assets without bytes.
    # The step run row lock makes an overlapping attempt wait, then find the names this one committed.
    def copy_all!(step_run, sources)
      WorkflowRunAsset.transaction do
        StepRun.where(id: step_run.id).lock.pick(:id)
        stored = []
        begin
          sources.each do |name, source|
            next if step_run.workflow_run.workflow_run_assets.exists?(name: name, produced_by_step_run_id: step_run.id)

            copy!(step_run, source, name, stored)
          end
        rescue StandardError
          stored.each { |file| file.delete rescue nil }
          raise
        end
      end
    end

    def source_asset(child_run, entry)
      step_run_ids = child_run.step_runs.where(step_id: entry["step_key"].to_i, state: "completed").pluck(:id)
      child_run.workflow_run_assets.where(produced_by_step_run_id: step_run_ids, name: entry["output_name"]).order(:id).last
    end

    def copy!(step_run, source, name, stored)
      asset = step_run.workflow_run.workflow_run_assets.new(
        name: name, produced_by_step_run: step_run, content_type: source.content_type, file_size: source.file_size, provenance: source.provenance
      )
      asset.file_attacher.attach(source.file)
      stored << asset.file
      asset.s3_key = asset.file.id
      asset.save!
    end

    private_class_method :copy_all!, :source_asset, :copy!
  end
end
