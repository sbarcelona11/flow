# frozen_string_literal: true

module Actions
  # One status poll of an asynchronous action's job, run by the workflow's status activity. It never raises for what the
  # provider answers: a raising status activity is retried 5 times and then fails the whole run.
  #
  # The workflow stops polling on any state but "processing", so a queued job and a job whose file is still being
  # fetched both report "processing" until the job is closed.
  class JobPoll
    ERROR_LIMIT = 500
    REFETCH_AFTER = 2 * ::Rest::MediaDownloader::DEADLINE_SECONDS

    def self.timed_out_message(job, label)
      minutes = ((job.deadline_at - job.created_at) / 60).round
      "#{label} did not finish within #{minutes} #{'minute'.pluralize(minutes)}. " \
        "It may still finish and charge for it; check #{label} before retrying."
    end

    def self.queued_timed_out_message(label)
      "Waited for a free slot at #{label} until its deadline, so the action was never sent."
    end

    def initialize(job, now: Time.current)
      @job = job
      @now = now
    end

    def call
      return @job.state unless @job.open?
      return awaiting_fetch if @job.provider_done_at
      return waiting if @job.state == "queued"
      return sent_unseen if @job.submitted_at.nil?
      return "processing" if within_hint?

      apply(read_status)
      settled
    rescue ActiveRecord::RecordNotFound
      "failed"
    end

    private

    # A job that left the queue and has no submit recorded was sent by a poll that did not come back (a retried status
    # activity finds it so). It is never sent again: it may have reached the provider.
    def sent_unseen
      @job.fail!("#{label} may have received this request, but the answer was lost. #{StepRunOutcome.unknown_advice(label)}",
                 unknown: true)
      @job.state
    end

    def transport = @transport ||= Connectors::Registry.for_target(@job.target_type).new

    def label
      @job.action_call&.target_label || "The provider"
    rescue StandardError
      "The provider"
    end

    # A file the provider already finished is never timed out: the provider did the work, and the deadline only judges a
    # job that was not seen done in time.
    def settled
      time_out if @job.open? && @job.provider_done_at.nil? && @now >= @job.deadline_at
      @job.open? ? "processing" : @job.state
    end

    def waiting
      return time_out_waiting if @now >= @job.deadline_at

      Pipeline.submit_queued(@job)
      @job.open? ? "processing" : @job.state
    end

    def time_out_waiting
      @job.time_out!(self.class.queued_timed_out_message(connector_label))
      @job.state
    end

    def connector_label
      transport.config_label(@job.kind_config, @job.project)
    rescue StandardError
      "the connector"
    end

    def time_out = @job.time_out!(self.class.timed_out_message(@job, label))

    def within_hint?
      return false if @job.last_polled_at.nil? || @now >= @job.deadline_at

      hint = poll_hint
      hint.present? && @now < @job.last_polled_at + hint
    end

    def poll_hint
      connection = transport.connection_for(@job.kind_config, @job.project)
      connection && transport.poll_hint_seconds(connection)
    rescue NotImplementedError, Connectors::Registry::Unknown
      nil
    end

    def read_status
      transport.status(@job.port_handle)
    rescue Connectors::Registry::Unknown
      Connectors::JobStatus.new(state: "failed", error: "The action's tool is no longer available")
    rescue StandardError => e
      Rails.logger.warn("[Actions] action_job=#{@job.id} status call raised #{e.class}")
      Connectors::JobStatus.new(state: "running", transient: true, error: e.class.name)
    end

    def apply(status)
      case status.state
      when "failed" then @job.fail!(AssetLink.redact(status.error.to_s).truncate(ERROR_LIMIT).presence || "The provider reported that the job failed")
      when "done" then done(status)
      else running(status)
      end
    end

    def running(status)
      errors = status.transient ? "consecutive_poll_errors + 1" : "0"
      open_rows.update_all([ "polls = polls + 1, consecutive_poll_errors = #{errors}, last_polled_at = ?", @now ])
      @job.reload
      @job.fail!("#{label} status could not be read #{ActionJob::POLL_ERROR_LIMIT} times in a row") if
        @job.open? && @job.consecutive_poll_errors >= ActionJob::POLL_ERROR_LIMIT
    end

    # The provider's own figure is only recorded: Budgets::Ledger keeps counting the estimate.
    def done(status)
      record_reported_cost(status.reported_cost_cents)
      return @job.complete!(result: AssetLink.redact(status.result)) unless status.file

      claimed = open_rows.where(provider_done_at: nil).update_all(provider_done_at: @now, fetch_enqueued_at: @now, last_polled_at: @now)
      FetchResultJob.perform_later(@job.id) if claimed == 1
      @job.reload
    end

    def record_reported_cost(cents)
      return unless cents && @job.action_call_id

      ActionCall.where(id: @job.action_call_id, outcome: nil).update_all(reported_cost_cents: cents)
    end

    # Stale means the job that was enqueued is gone (a lost enqueue or a worker that died), not that it is slow: a live
    # fetch is bounded by the download deadline.
    def awaiting_fetch
      stale = @job.fetch_enqueued_at.nil? || @job.fetch_enqueued_at < @now - REFETCH_AFTER
      claimed = stale && open_rows.where(fetch_enqueued_at: @job.fetch_enqueued_at).update_all(fetch_enqueued_at: @now)
      FetchResultJob.perform_later(@job.id) if claimed == 1
      "processing"
    end

    def open_rows = ActionJob.where(id: @job.id, state: ActionJob::OPEN_STATES)
  end
end
