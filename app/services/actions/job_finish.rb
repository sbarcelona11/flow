# frozen_string_literal: true

module Actions
  # The finish activity's work for an asynchronous action backed by an ActionJob. It only reads the job: the file was
  # already stored by FetchResultJob, because this activity's 60 s timeout cannot hold a download.
  class JobFinish
    def initialize(step_run:, job:, config:, stopped:)
      @step_run = step_run
      @job = job
      @config = config
      @stopped = stopped
    end

    def call
      @job.reload
      return stopped_result if @stopped || StepRunOutcome.terminal?(@step_run)

      # The workflow only gets here with the job open when its own deadline passed.
      @job.time_out!(give_up_message) if @job.open?
      case @job.state
      when "completed" then complete
      when "timed_out" then close(@job.provider_done_at ? "succeeded" : "failed", :action_timed_out, @job.error)
      else fail_with_reason
      end
    rescue ActiveRecord::RecordNotFound
      close("unknown", :action_outcome_unknown, "#{label} could not be read back. #{StepRunOutcome.unknown_advice(label)}")
    end

    private

    def effect = @config["effect"]

    def action_call = @action_call ||= @job.action_call || ActionCall.where(step_run: @step_run).order(:id).last

    def label
      action_call&.target_label || "The provider"
    rescue StandardError
      "The provider"
    end

    def give_up_message
      return JobPoll.queued_timed_out_message(connector_label) if @job.state == "queued"
      return JobPoll.timed_out_message(@job, label) unless @job.provider_done_at

      "#{label} finished, but its result could not be fetched in time. Check #{label} for the result."
    end

    def connector_label
      Connectors::Registry.for_target(@job.target_type).new.config_label(@job.kind_config, @job.project)
    rescue StandardError
      "the connector"
    end

    def complete
      StepRunOutcome.complete!(@step_run, action_call, @config, payload, asset: @job.workflow_run_asset) do |call|
        "Called #{label} (#{effect}) in #{(call.duration_ms / 1000.0).round(1)} s"
      end
    end

    def payload
      case @job.result
      when nil then ""
      when Hash, Array, String then AssetLink.redact(@job.result)
      else JSON.generate(@job.result)
      end
    end

    def fail_with_reason
      reason = @job.error.presence || "#{label} did not complete."
      return close("unknown", :action_outcome_unknown, reason) if @job.outcome_unknown

      # The provider did its work when only the download failed, so the call counts as made.
      close(@job.provider_done_at ? "succeeded" : "failed", :action_failed, reason)
    end

    def close(call_outcome, category, message)
      message = AssetLink.redact(message)
      @step_run.with_lock do
        action_call.finish!(outcome: call_outcome, error: message) if action_call&.outcome.nil?
        StepRunOutcome.fail!(@step_run, category, message)
      end
    end

    # The step ended while the job ran: its result no longer becomes the step's, but the job and the call are closed so
    # neither reads as still running. A job that was already submitted may have charged, so it closes as unknown.
    def stopped_result
      state = StepRunOutcome.terminal?(@step_run) ? @step_run.state.to_s : @stopped.to_s
      # The job closes before the step run is locked, so a fetch finishing at the same moment never waits on this lock.
      close_job(state) if @job.open?
      @step_run.with_lock do
        close_stopped_call(state) if action_call && action_call.outcome.nil?
        { "outcome" => state }
      end
    end

    # A queued job was never sent: nothing may have reached the provider, so it is not unknown. A poll can send it
    # between the read and the close, in which case it is no longer queued and closes as a sent job does.
    def close_job(state)
      return if @job.state == "queued" && @job.cancel_unsent!(Pipeline::CANCELLED_UNSENT)

      @job.fail!("The step ended as #{state} while #{label} ran. #{StepRunOutcome.unknown_advice(label)}",
                 unknown: true)
    end

    def close_stopped_call(state)
      return action_call.finish!(outcome: "succeeded") if @job.state == "completed"

      action_call.finish!(outcome: "unknown",
                          error: "The step ended as #{state} while #{label} ran. #{StepRunOutcome.unknown_advice(label)}")
    end
  end
end
