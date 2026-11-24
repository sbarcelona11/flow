# frozen_string_literal: true

module Actions
  # Downloads the file of a finished asynchronous action into a run asset. It is a Solid Queue job, not part of the
  # finish activity, because that activity's 60 s timeout is fixed in workflow code and cannot hold a download of up to
  # 500 MB. The status poll keeps answering "processing" until this job has closed the ActionJob.
  class FetchResultJob < ApplicationJob
    queue_as :default

    ERROR_LIMIT = 500

    def perform(action_job_id)
      job = ActionJob.find_by(id: action_job_id)
      return unless job

      begin
        job.with_lock { fetch(job) }
      rescue StandardError => e
        # The transaction is rolled back (and with it any half-written asset); the job is closed outside it.
        Rails.logger.warn("[Actions] action_job=#{job.id} result fetch raised #{e.class}")
        close_after_error(job)
      end
    end

    private

    def fetch(job)
      return unless job.open? && job.provider_done_at

      result = Connectors::Registry.for_target(job.target_type).new.finish(job.port_handle)
      begin
        store(job, result)
      ensure
        result.file&.io.then { |io| io.close! if io.respond_to?(:close!) }
      end
    end

    def store(job, result)
      unless result.ok?
        message = result.error.to_s.truncate(ERROR_LIMIT).presence || "#{label(job)} finished, but its result could not be fetched"
        return job.fail!(message, unknown: result.unknown?)
      end
      return job.fail!("#{label(job)} finished, but returned no file") unless result.file

      asset = MediaAsset.write!(step_run: job.step_run, name: output_name(job), file_result: result.file)
      job.complete!(asset: asset)
      asset.destroy! unless job.workflow_run_asset_id == asset.id
    end

    def output_name(job) = job.kind_config["output_name"].presence || Step::ACTION_DEFAULT_OUTPUT_NAME

    def close_after_error(job)
      job.fail!("#{label(job)} finished, but its result could not be fetched or stored")
    rescue ActiveRecord::RecordNotFound
      nil
    end

    def label(job)
      job.action_call&.target_label || "The provider"
    rescue StandardError
      "The provider"
    end
  end
end
