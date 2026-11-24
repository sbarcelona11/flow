# frozen_string_literal: true

module Actions
  # Downloads the file of a finished asynchronous action into a run asset. It is a Solid Queue job, not part of the
  # finish activity, because that activity's 60 s timeout is fixed in workflow code and cannot hold a download of up to
  # 500 MB. The status poll keeps answering "processing" until this job has closed the ActionJob.
  #
  # No lock is held while the file downloads or uploads: a cancel or a timeout closes the job at any moment, and this
  # job then discards what it fetched. Only the final close is done under the job's row lock, and it is short.
  class FetchResultJob < ApplicationJob
    queue_as :default

    ERROR_LIMIT = 500
    # fetch_enqueued_at holds the time the poll enqueued the fetch; a job that takes the fetch moves it this far into the
    # future, so a second job for the same ActionJob sees a live claim and leaves. It is the download deadline plus the
    # time to upload the file.
    LEASE_SECONDS = ::Rest::MediaDownloader::DEADLINE_SECONDS + 300

    def perform(action_job_id)
      job = ActionJob.find_by(id: action_job_id)
      return unless job && claim(job)

      fetch(job)
    rescue ActiveRecord::RecordNotFound
      nil
    end

    private

    def claim(job)
      now = Time.current
      ActionJob.where(id: job.id, state: ActionJob::OPEN_STATES).where.not(provider_done_at: nil)
               .where("fetch_enqueued_at IS NULL OR fetch_enqueued_at <= ?", now)
               .update_all(fetch_enqueued_at: now + LEASE_SECONDS) == 1
    end

    def fetch(job)
      result = Connectors::Registry.for_target(job.target_type).new.finish(job.port_handle)
      asset = nil
      begin
        asset = store(job, result)
        close(job, asset) if asset
      ensure
        result.file&.io.then { |io| io.close! if io.respond_to?(:close!) }
      end
    rescue StandardError => e
      Rails.logger.warn("[Actions] action_job=#{job.id} result fetch raised #{e.class}")
      asset&.destroy
      close_after_error(job)
    end

    # Returns the stored asset, or nil when the job was closed or failed instead.
    def store(job, result)
      unless result.ok?
        message = AssetLink.redact(result.error.to_s).truncate(ERROR_LIMIT).presence || "#{label(job)} finished, but its result could not be fetched"
        return job.fail!(message, unknown: result.unknown?) && nil
      end
      return job.fail!("#{label(job)} finished, but returned no file") && nil unless result.file
      return unless job.reload.open?

      MediaAsset.write!(step_run: job.step_run, name: output_name(job), file_result: result.file)
    end

    def close(job, asset)
      job.with_lock do
        next job.complete!(asset: asset) if job.open?

        asset.destroy!
      end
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
