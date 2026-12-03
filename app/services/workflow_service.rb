# frozen_string_literal: true

class WorkflowService
  # A run was saved but its Temporal execution could not be started. Raised by
  # #dispatch!, not returned: an undispatched run is an outage, and logging a line
  # while handing back a run that looks started lets a queue stall go unnoticed.
  # #start reports it and leaves the run to WorkflowRunRelay, since the run is
  # committed and WILL start: telling the person it failed, and then starting it,
  # would be the worse answer.
  DispatchFailed = Class.new(StandardError)
  SignalLost = Class.new(StandardError)
  WAIT_STEP_APPROVAL_REFUSAL = "Wait steps continue on their own; skip the step to stop waiting."
  ACTION_STEP_APPROVAL_REFUSAL = "Action steps finish on their own; skip the step to stop waiting for it."
  # The default of #enqueue's `runner_id:`, telling "no pick" apart from a pick of nil.
  RUNNER_NOT_PICKED = Object.new.freeze
  # failure_reason of a run whose team had no member who could take it.
  TEAM_UNAVAILABLE = "team_unavailable"
  MISSING_INPUT = "missing_input"

  EDITABLE_OUTPUT_EXTENSIONS = %w[.md .txt].freeze
  MAX_EDITED_OUTPUT_BYTES = 200 * 1024
  MAX_REVISION_INSTRUCTION_LENGTH = 2_000
  APPROVAL_RESOLVED = "This approval was already resolved."
  CHILD_RETRY_REFUSAL = "Retry this item from its parent run."
  ALREADY_RETRIED = "This run was already retried. Retry the latest run instead."
  RETRY_STILL_OPEN = "This run was already retried and that retry is still running. Wait for it to finish or cancel it, then retry again."
  RETRY_COMPLETED = "This run was already retried and the retry completed."
  MAX_RETRY_CHAIN = 50
  APPROVAL_NOT_OPEN = "This approval has not opened yet, so it can't be skipped."

  class << self
    # Raises Versions::StaleVersion when `base_version` is behind.
    def update(workflow:, params:, actor:, base_version: nil)
      attrs = params.to_h
      incoming_config = attrs.delete("config")
      Versions.save!(workflow, actor: actor, base_version: base_version) do
        workflow.merge_config!(incoming_config) if incoming_config.present?
        workflow.update!(attrs) if attrs.any?
      end
      true
    rescue ActiveRecord::RecordInvalid
      false
    end

    def start(**args)
      run = enqueue(**args)
      dispatch_or_leave_to_relay(run) if run.persisted?
      run
    end

    # Creates the run and enrols it in the outbox, without dialling Temporal: the
    # half a caller holding a database lock may do. Dispatch it after the commit
    # (#dispatch_or_leave_to_relay), never inside the transaction — a rolled-back
    # run whose execution already started, or a started run whose row a failed
    # RPC rolled back, is what that ordering produced.
    #
    # `runner_id` is a pick made at launch (the run drawer, the API, a trigger_*
    # tool): an id, or nil for hosted. Left out, the run takes the runner of the
    # run it retries, otherwise its workflow's (DESIGN.md §3.3). Either way it is
    # frozen on the run here; retries and later steps read it from the run.
    #
    # `team:` hands the run to the member ProjectTeams::Picker chooses. When no
    # member can take it, the run is still created — owned by `user`, the person
    # or trigger author who caused it — with every step failed on the reason, and
    # #dispatch! ends it without an execution (docs/design/project-teams.md).
    def enqueue(workflow:, project:, user:, source:, task: nil, mode: :interactive, overrides: {}, input_asset_ids: [], repository_ids: [], agent_runtime: nil, requested_model: nil, shared_context: {},
                retried_from: nil, idempotency_key: nil, runner_id: RUNNER_NOT_PICKED, team: nil, originating_run: Current.originating_run, inputs: nil,
                parent_step_run: nil, item_index: nil, item_key: nil)
      runner_picked = !runner_id.equal?(RUNNER_NOT_PICKED)
      parent = parent_step_run&.workflow_run
      if parent
        originating_run = parent
        project, user, team, mode, source, task = parent.project, parent.user, parent.team, parent.mode, :parent_step, nil
        agent_runtime ||= parent.agent_runtime
        shared_context = child_shared_context(parent).merge(shared_context.to_h.stringify_keys)
      end
      pick = team && !parent && ProjectTeams::Picker.call(team: team, workflow: workflow, agent_runtime: agent_runtime)
      user = pick.user if pick&.picked?
      run = project.workflow_runs.new(
        parent_step_run: parent_step_run,
        root_run_id: parent&.root_id,
        item_index: item_index,
        item_key: item_key,
        team: team,
        runner_id: runner_picked ? runner_id.presence : (retried_from ? retried_from.runner_id : workflow.runner_id),
        workflow: workflow,
        budget_cents: parent_step_run&.step&.kind_config.to_h.dig("budget_cents") || workflow.budget_cents,
        step_graph: Workflows::RunGraph.snapshot(workflow),
        user: user,
        source: source,
        retried_from_run: retried_from,
        idempotency_key: idempotency_key.presence,
        board_task_id: task&.id,
        impersonated: Current.user_session&.impersonator_id.present? || originating_run&.impersonated? || false,
        mode: mode,
        step_overrides: overrides,
        input_asset_ids: input_asset_ids,
        repository_ids: repository_ids,
        agent_runtime: agent_runtime.presence,
        shared_context: { "requested_model" => requested_model.presence }.compact.merge(manual_period(workflow, source)).merge(shared_context.to_h.stringify_keys)
      )

      run.errors.add(:workflow, "has been deleted") if workflow.deleted?
      return run if run.errors.any?

      if runner_picked && (error = Runners::Interface.selection_error(runner_id, project: project))
        run.errors.add(:base, error)
        return run
      end

      validate_agent_credentials!(run, project, user) unless pick && !pick.picked?
      return run if run.errors.any?

      validate_mode!(run, workflow, overrides)
      return run if run.errors.any?

      validate_revocations!(run, workflow, project)
      return run if run.errors.any?

      validate_data_flow!(run, workflow, project, input_asset_ids)
      return run if run.errors.any?

      resolved = Workflows::RunInputs.resolve(workflow, inputs)
      if inputs && resolved.errors.any?
        resolved.errors.each { |message| run.errors.add(:inputs, message) }
        return run
      end
      run.shared_context = run.shared_context.except("input").merge(resolved.context)

      # Enrol the run in the outbox in the very write that creates it. From here
      # on a dispatch that never lands is a row the relay can find, instead of a
      # run indistinguishable from one the worker simply has not reached yet.
      run.relay_state = parent_step_run ? "dispatched" : "pending"
      run.failure_reason = TEAM_UNAVAILABLE if pick && !pick.picked?
      run.failure_reason ||= MISSING_INPUT if resolved.missing.any?
      return run unless save_retry_once(run, retried_from)

      step_ids = workflow.steps.not_deleted.order(:position).pluck(:id)
      if step_ids.any?
        steps_by_id = workflow.steps.not_deleted.index_by(&:id)
        StepRun.insert_all!(step_ids.map do |step_id|
          { workflow_run_id: run.id, step_id: step_id, approval_snapshot: StepRun.approval_snapshot_for(steps_by_id[step_id]) }
        end)
        run.increment!(:step_runs_count, step_ids.size)
      end

      if run.failure_reason == TEAM_UNAVAILABLE
        run.step_runs.find_each { |step_run| step_run.mark_failed!(pick.message) }
      elsif run.failure_reason == MISSING_INPUT
        message = Workflows::RunInputs.missing_message(resolved.missing)
        run.step_runs.find_each { |step_run| step_run.mark_failed!(message) }
      else
        record_activity(run, :workflow_started)
      end
      broadcast_task_updated(run)

      run
    end

    # Dispatches once every open transaction has committed. A failure is reported
    # and left to WorkflowRunRelay, which re-drives the run within RELAY_GRACE.
    def dispatch_or_leave_to_relay(run)
      ActiveRecord.after_all_transactions_commit do
        dispatch!(run)
      rescue DispatchFailed => e
        Rails.logger.error("[WorkflowService] #{e.message}; WorkflowRunRelay will retry")
        Sentry.capture_exception(e) if defined?(Sentry)
      end
    end

    # Turns a saved run into a Temporal execution, and is the only thing allowed
    # to call that done.
    #
    # Loud on purpose. This used to be a bare call whose return value was
    # discarded, under a `rescue StandardError` that logged one line and handed
    # back a run that read as started. TemporalService.start_workflow does not
    # raise on a failed RPC — it returns { ok: false, ... } — so a Temporal outage
    # never even reached that rescue: it produced a committed run nobody would
    # ever execute, and a success response. Now the caller gets an exception (and
    # Sentry an event), while the run stays enrolled in the outbox so
    # WorkflowRunRelay re-drives it within WorkflowRun::RELAY_GRACE.
    #
    # Safe to call again, which is what makes the relay safe: the execution id is
    # per-run and duplicates are rejected, with a rejected duplicate reported as
    # success — the execution this run needs already exists.
    #
    # A run on a runner is checked here, so every launch path and the relay pass
    # through Runners::Core::Selection before anything executes (DESIGN.md §3.4).
    def dispatch!(run)
      return if fail_before_start(run)
      return if fail_on_runner_refusal(run)

      run.increment!(:relay_attempts)
      result = TemporalWorkflowRegistry.start_workflow_execution(run)

      if result.is_a?(Hash) && result[:ok]
        # update_columns, not update!: relay bookkeeping is not a change anyone
        # should be notified about, and update! would fire the run's broadcast on
        # every single start.
        run.update_columns(relay_state: "dispatched", relay_error: nil, updated_at: Time.current)
        return result
      end

      error = result.is_a?(Hash) ? result[:error] : "start_workflow_execution returned #{result.inspect}"
      run.update_columns(relay_error: error.to_s.first(255), updated_at: Time.current)

      # A deployment that has switched Temporal off has no executor to dispatch to
      # and no relay to recover with — the relay is itself a Temporal schedule.
      # Nothing is stranded, because nothing was ever going to run. Development and
      # test work this way; production does not, which is why the check is on the
      # deployment's own switch and not on the shape of the error.
      unless TemporalService.enabled?
        Rails.logger.info("[WorkflowService] Temporal is disabled; run ##{run.id} was not dispatched")
        return result
      end

      raise DispatchFailed, "WorkflowRun ##{run.id} was not dispatched to Temporal: #{error}"
    end

    def cancel(run:)
      SessionAdmissionService.transaction do
        run.lock!
        run.update!(stop_requested_at: run.stop_requested_at || Time.current)
      end
      cancel_open_child_runs(run)
      send_signal(run, "workflow_cancelled")
      cancel_active_step_runs(run)
      run.cancel! if run.may_cancel?
      record_activity(run, :workflow_cancelled)
      broadcast_task_updated(run)
    end

    # Cancellation fan-out that crashed halfway leaves a run carrying a stop
    # marker over step runs that are still pending. Reconciliation replays just
    # the fan-out — the activity entry was already written by #cancel.
    def repair_cancellation(run)
      cancel_open_child_runs(run)
      cancel_active_step_runs(run)
      broadcast_task_updated(run)
    end

    # A run that finishes did not fail on its budget: a step it skipped past was refused, and
    # that step run keeps the category and message. Fail and cancel keep the reason.
    def complete(run:)
      run.complete! if run.may_complete?
      WorkflowRun.where(id: run.id, failure_reason: "budget_exceeded").update_all(failure_reason: nil)
      run.failure_reason = nil if run.failure_reason == "budget_exceeded"
      record_activity(run, :workflow_completed)
      broadcast_task_updated(run)
    end

    def fail(run:)
      run.fail! if run.may_fail?
      # A run fails when its Temporal execution crashes (e.g. an activity errored
      # before it could mark its own step). Without this, the step that was in
      # flight keeps its `running`/`pending` state forever while the run reads
      # `failed` — get_workflow_run then shows a completed-but-failed run with a
      # step still "running". Fan out the failure the same way #cancel does.
      fail_active_step_runs(run)
      record_activity(run, :workflow_failed)
      broadcast_task_updated(run)
    end

    # A step whose runner is refused when its session is about to be built
    # (SessionService.create_for_workflow_step). The step carries the message;
    # the run's execution then ends failed the way a credential preflight does.
    # Several ready steps can be refused at once; the one that records the run's
    # failure_reason, under the run's lock, is the one that comments on the task.
    def fail_step_on_runner_refusal(step_run:, refusal:)
      step_run.mark_failed!(refusal.message)
      run = step_run.workflow_run
      first = run.with_lock do
        next false if run.failure_reason.present?

        run.update!(failure_reason: refusal.reason)
        true
      end
      post_runner_refusal_comment(run, refusal) if first
    end

    def approve_step(step_run:)
      step_run.mark_completed!
      send_signal(step_run.workflow_run, "step_completed", step_run.id)
    end

    # A revise leaves the approval waiting_input with decision "revised": the workflow completes it when it starts
    # the new version (Activities::Workflow::StartRevisionActivity), so a worker that predates revisions keeps
    # waiting instead of reading a completed approval as approved.
    def resolve_approval(step_run:, user:, decision:, note: nil, instruction: nil)
      return request_revision(step_run, user, instruction) if decision == :revise
      return { ok: false, error: Approvals::Deciders.refusal(step_run) } unless Approvals::Deciders.may_decide?(step_run, user)

      result = step_run.with_lock do
        next { ok: false, error: APPROVAL_RESOLVED } unless open_for_decision?(step_run)

        suffix = note.present? ? ": #{note}" : ""
        approver = user.name.presence || user.email
        if decision == :approve
          step_run.update!(step_note: [ step_run.step_note.presence, "Approved by #{approver}#{suffix}" ].compact.join("\n"))
          step_run.mark_completed!
        else
          step_run.mark_failed!("Rejected by #{approver}#{suffix}", error_category: :approval_rejected)
        end
        { ok: true }
      end
      send_signal(step_run.workflow_run, decision == :approve ? "step_completed" : "step_rejected", step_run.id) if result[:ok]
      result
    end

    # A reviewer's edit is a new row beside the original, attributed to the same
    # producing step run: injection reads the newest row of a name from one producer.
    def edit_approval_output(step_run:, asset:, user:, content:)
      run = step_run.workflow_run
      return { error: "You are not allowed to edit this run's outputs." } unless Approvals::Deciders.may_decide?(step_run, user)

      error = edit_content_error(asset, content)
      step_run.with_lock do
        next { error: APPROVAL_RESOLVED } unless open_for_decision?(step_run)
        next { error: "This approval step does not allow editing outputs." } unless step_run.step.approval_allow_edit?
        next { error: "That file is not an output of a step this approval waits on." } unless editable_source?(step_run, asset)
        next { error: error } if error
        next { error: "This output changed since you opened it. Reload and edit the latest version." } unless newest_output?(step_run, asset)

        edited = create_edited_asset(run, asset, user, content)
        editor = user.name.presence || user.email
        entry = "Edited #{editor}: #{asset.name}"
        step_run.update!(step_note: [ step_run.step_note.presence, entry ].compact.join("\n"))
        { ok: true, asset: edited }
      end
    end

    # Retrying a step while its run's Temporal workflow execution is still open
    # (e.g. the "Retry" action on a waiting_input step) signals the live
    # execution. Once the execution has closed (the run itself is failed —
    # the common case, since the "Retry session" action only appears then),
    # signals go nowhere, so a brand-new WorkflowRun is started
    # instead of trying to resume the closed one, reusing the original run's
    # parameters. The old failed run is left as-is; the new run runs every
    # step fresh. The board card's "Retry" (TaskService.trigger_workflow) is a
    # separate path: it starts a new run that re-runs its action steps like any
    # trigger, and the resend confirmation below does not cover it.
    # The run a retry asked of `run` would re-run: the newest run that retried it, or `run` itself when that one can't be retried.
    def retry_target(run)
      newest = newest_retry(run)
      retry_chain_refusal(run, newest) ? run : newest
    end

    def retry_step(step_run:, confirm_resend: false, resend_ending: "Check them, then confirm.")
      run = step_run.workflow_run
      in_place = TemporalService.workflow_open?(workflow_execution_id(run))
      # A closed child run would start a new top-level run, detached from its parent and carrying whoever retried
      # it as the starter: the parent's run is where the item is run again.
      return { ok: false, error: CHILD_RETRY_REFUSAL } if run.child? && !in_place
      if !in_place && (refusal = retry_chain_refusal(run, newest_retry(run)))
        return { ok: false, error: refusal }
      end

      unless confirm_resend
        target = in_place ? run : retry_target(run)
        labels = target.resendable_action_calls(step_id: in_place ? step_run.step_id : nil).map(&:target_label).uniq
        return { ok: false, error: resend_refusal(labels, resend_ending) } if labels.any?
      end

      if in_place
        retry_step_in_place(run, step_run)
      else
        retry_closed_run(run)
      end
    end

    def skip_step(step_run:, user:, reason: nil)
      unless Approvals::Deciders.may_act?(step_run, user)
        return { ok: false, error: step_run.approval? ? Approvals::Deciders.refusal(step_run) : step_run.workflow_run.not_yours_message }
      end

      refused = step_run.with_lock do
        error = step_run.approval? ? approval_skip_refusal(step_run) : (APPROVAL_RESOLVED if step_run.decision.present?)
        next error if error

        step_run.mark_skipped!(reason || "Skipped by user")
        nil
      end
      return { ok: false, error: refused } if refused

      send_signal(step_run.workflow_run, "step_skipped", step_run.id)
      { ok: true }
    end

    def resend_refusal(labels, ending = "Check them, then confirm.")
      "This retry would send these actions again: #{labels.join(', ')}. #{ending}"
    end

    # The V1 execution does not poll: it waits on this signal for up to 23 hours,
    # so a wake-up that an open run never got is reported, not just logged.
    # TemporalService.send_signal returns { ok: false } instead of raising.
    def notify_container_finished(step_run:)
      execution_id = workflow_execution_id(step_run.workflow_run)
      result = TemporalService.send_signal(execution_id, :container_finished, step_run.id)
      return result if result[:ok]

      if %i[running unknown].include?(TemporalService.execution_state(execution_id))
        lost = SignalLost.new("container_finished for step_run ##{step_run.id} did not reach #{execution_id}: #{result[:error]}")
        Rails.logger.error("[WorkflowService] #{lost.message}")
        Sentry.capture_exception(lost) if defined?(Sentry)
      end
      result
    rescue StandardError => e
      Rails.logger.error("[WorkflowService] Failed to signal container_finished for step_run ##{step_run.id}: #{e.message}")
    end

    # An input's message already names its field ("Since: is required"), so it reads without the attribute prefix.
    def error_sentence(run)
      (run.errors[:inputs].presence || run.errors.full_messages).to_sentence.presence
    end

    private

    # Under the lock: an approval is skipped only while it is open, or, when nothing names reviewers
    # for it, as before (a pending one included). A resolved state is never overwritten.
    def approval_skip_refusal(step_run)
      return APPROVAL_RESOLVED if step_run.decision.present? || %w[completed failed skipped cancelled].include?(step_run.state.to_s)

      named = Approvals::Deciders.named?(step_run) || Approvals::Deciders.named_by_step?(step_run)
      APPROVAL_NOT_OPEN if named && !open_for_decision?(step_run)
    end

    def open_for_decision?(step_run) = step_run.waiting_input? && step_run.decision.nil?

    def request_revision(step_run, user, instruction)
      unless Approvals::Deciders.may_decide?(step_run, user)
        named = Approvals::Deciders.named?(step_run)
        return { ok: false, error: named ? Approvals::Deciders.refusal(step_run) : "You are not allowed to decide this approval." }
      end

      instruction = instruction.to_s.strip
      error = revision_instruction_error(instruction)
      return { ok: false, error: error } if error

      result = step_run.with_lock do
        next { ok: false, error: APPROVAL_RESOLVED } unless open_for_decision?(step_run)

        refusal = revision_refusal(step_run)
        next { ok: false, error: refusal } if refusal

        reviewer = user.name.presence || user.email
        step_run.update!(decision: "revised", revision_instruction: instruction,
                         step_note: [ step_run.step_note.presence, "Revision requested by #{reviewer}: #{instruction}" ].compact.join("\n"))
        { ok: true }
      end
      send_signal(step_run.workflow_run, "step_revised", step_run.id) if result[:ok]
      result
    end

    def revision_instruction_error(instruction)
      return "Say what the new version should change: the instruction is required." if instruction.empty?

      "The instruction can be at most 2,000 characters." if instruction.length > MAX_REVISION_INSTRUCTION_LENGTH
    end

    # The counter is the run's revised approval step runs of this step, so it holds across the reopened reviews.
    def revision_refusal(step_run)
      step = step_run.step
      allowed = step.approval_max_revisions
      return "This approval step does not allow requesting another version." unless allowed.positive?
      return "This approval has no agent step to run again." unless step.approval_producer_step

      used = StepRun.where(workflow_run_id: step_run.workflow_run_id, step_id: step.id, decision: "revised").count
      "No more versions can be requested: this review allows #{allowed}." if used >= allowed
    end

    def edit_content_error(asset, content)
      unless EDITABLE_OUTPUT_EXTENSIONS.include?(File.extname(asset.name).downcase)
        return "Only .md and .txt outputs can be edited."
      end
      return "An edit can be at most 200 KB." if content.bytesize > MAX_EDITED_OUTPUT_BYTES

      "The edit is not valid UTF-8 text." unless content.dup.force_encoding(Encoding::UTF_8).valid_encoding?
    end

    def editable_source?(step_run, asset)
      producer = asset.produced_by_step_run
      asset.workflow_run_id == step_run.workflow_run_id && producer.present? &&
        step_run.step.depends_on_step_ids.include?(producer.step_id)
    end

    def newest_output?(step_run, asset)
      run = step_run.workflow_run
      producer_ids = run.step_runs.where(step_id: step_run.step.depends_on_step_ids).ids
      run.workflow_run_assets.where(produced_by_step_run_id: producer_ids, name: asset.name).maximum(:id) == asset.id
    end

    def create_edited_asset(run, original, user, content)
      content = content.dup.force_encoding(Encoding::UTF_8)
      step_run = original.produced_by_step_run
      run.workflow_run_assets.create!(
        name: original.name,
        produced_by_step_run: step_run,
        content_type: original.content_type,
        file_size: content.bytesize,
        s3_key: "workflow_runs/#{run.id}/steps/#{step_run.id}/#{original.name}",
        file: StringIO.new(content),
        edited_by: user,
        edited_at: Time.current,
        supersedes: original
      )
    end

    def retry_step_in_place(run, step_run)
      new_step_run = StepRun.next_attempt!(workflow_run: run, step: step_run.step)
      result = send_signal(run, "step_retried",
                  { "old_step_run_id" => step_run.id, "new_step_run_id" => new_step_run.id })

      unless result[:ok]
        new_step_run.destroy
        return { ok: false, error: "Failed to retry: #{result[:error]}" }
      end

      { ok: true }
    end

    # A run is retried once: a second retry would not see what the first one finished and would run its items again. The
    # retried run's row is locked for the check and the insert, so two retries started together can't both win.
    def save_retry_once(run, retried_from)
      return run.save unless retried_from

      retried_from.with_lock do
        if WorkflowRun.exists?(retried_from_run_id: retried_from.id)
          run.errors.add(:base, ALREADY_RETRIED)
          false
        else
          run.save
        end
      end
    end

    # The run a retry of `run` is a retry of: `run` itself, or the newest run that retried it, however many retries on.
    def newest_retry(run)
      MAX_RETRY_CHAIN.times do
        later = WorkflowRun.where(retried_from_run_id: run.id).order(:id).last
        return run unless later

        run = later
      end
      run
    end

    # Why the newest run of a chain can't be retried, or nil when it can (failed, or cancelled after it was itself a retry).
    def retry_chain_refusal(run, newest)
      return nil if newest.equal?(run)
      return nil if newest.failed? || (newest.cancelled? && newest.retried_from_run_id)

      newest.completed? ? RETRY_COMPLETED : RETRY_STILL_OPEN
    end

    def retry_closed_run(run)
      newest = newest_retry(run)
      if (refusal = retry_chain_refusal(run, newest))
        return { ok: false, error: refusal }
      end

      asked = run
      run = newest
      return { ok: false, error: "This run can't be retried right now." } unless run.failed? || (run.cancelled? && run.retried_from_run_id)

      new_run = start(
        workflow: run.workflow,
        project: run.project,
        user: run.user,
        task: run.board_task,
        mode: run.mode,
        overrides: run.step_overrides,
        input_asset_ids: run.input_asset_ids,
        repository_ids: run.repository_ids,
        agent_runtime: run.agent_runtime,
        shared_context: run.shared_context,
        **retry_inputs(run),
        source: :retry,
        retried_from: run,
        team: run.team
      )

      unless new_run.persisted?
        return { ok: false, error: retry_refusal(new_run) }
      end

      notice = "Run ##{asked.id} was already retried, so its latest run ##{run.id} was retried." unless asked.equal?(run)
      { ok: true, run: new_run, notice: notice }.compact
    end

    # A child run reads the parent's period and fire time, and the model the starter asked for.
    def child_shared_context(parent)
      parent.shared_context.to_h.slice("requested_model", "period", "fired_at")
    end

    def manual_period(workflow, source)
      %w[web mcp].include?(source.to_s) ? Schedules::RunContext.manual(workflow) : {}
    end

    # The values the person gave, checked again against what the workflow declares now.
    def retry_inputs(run)
      return {} if Workflows::RunInputs.declared(run.workflow).empty?

      names = Workflows::RunInputs.declared(run.workflow).map(&:name)
      { inputs: run.shared_context["input"].to_h.slice(*names) }
    end

    def retry_refusal(new_run)
      message = error_sentence(new_run) || "Could not start a new run."
      required = new_run.errors[:inputs].any? { |error| error.end_with?(": is required") }
      required ? "#{message}. Start a new run from the form instead." : message
    end


    def workflow_execution_id(run)
      run.execution_workflow_id
    end

    def send_signal(run, signal_name, payload = nil)
      TemporalService.send_signal(workflow_execution_id(run), signal_name, payload)
    rescue StandardError => e
      Rails.logger.error("[WorkflowService] Failed to send signal #{signal_name} for run ##{run.id}: #{e.message}")
      { ok: false, error: e.message }
    end

    # Every step runs an agent, so a run whose owner has no login in this company
    # would only be cancelled at admission. Which agent each step needs is
    # resolved per step at launch (SessionService.preflight_agent_credential!).
    def validate_agent_credentials!(run, project, user)
      return if user.nil? || AgentCredential.exists?(user_id: user.id, company_id: project.company_id)

      run.errors.add(:base, AgentCredential::PreflightError::NO_CREDENTIALS)
    end

    # A step's own "Auto-run available" is a ceiling: an override may hold an
    # auto step for input, never run a step that requires input unattended.
    def validate_mode!(run, workflow, overrides)
      steps = workflow.steps.not_deleted.select(&:runs_session?)

      forced_auto = steps.select { |step| !step.allow_non_interactive && overrides.dig(step.id.to_s, "auto_run") }
      if forced_auto.any?
        run.errors.add(:base, "Cannot run automatically: steps #{forced_auto.map(&:name).join(', ')} require user interaction")
        return
      end

      return unless run.non_interactive?

      blocking_steps = steps.reject do |step|
        override = overrides[step.id.to_s]
        override ? override["auto_run"] : step.allow_non_interactive
      end

      return if blocking_steps.empty?

      names = blocking_steps.map(&:name)
      run.errors.add(:mode, "Cannot run fully automatic: steps #{names.join(', ')} require user interaction")
    end

    # A step on content its publisher revoked is refused before the run exists. Unlike the data-flow check below, a
    # check that cannot finish refuses the run too: this one is a security stop.
    def validate_revocations!(run, workflow, project)
      errors = Packages::RevocationCheck.errors(workflow, project: project)
      run.errors.add(:base, "This workflow can't run: #{errors.first(3).join(' ')}") if errors.any?
    rescue StandardError => e
      Rails.logger.error("[WorkflowService] Revocation check crashed: #{e.class}: #{e.message}")
      Sentry.capture_exception(e) if defined?(Sentry)
      run.errors.add(:base, "This workflow can't run: checking whether a package it uses was revoked failed. Try again.")
    end

    # What would fail a step for certain — a reference that cannot be honoured, a
    # required input nothing can provide — refuses the run instead of spending a
    # session on it. A check that raises does not stand between a user and a
    # workflow that ran yesterday: it is reported, and the run goes ahead.
    def validate_data_flow!(run, workflow, project, input_asset_ids)
      errors = DataFlow::Check.for_workflow(workflow, project: project, run_input_asset_ids: input_asset_ids,
                                                            **Triggers::OutputCatalog.check_options(workflow)).errors
      return if errors.empty?

      run.errors.add(:base, "This workflow would fail: #{errors.map(&:message).first(3).join(' ')}")
    rescue StandardError => e
      Rails.logger.error("[WorkflowService] Data-flow check crashed: #{e.class}: #{e.message}")
      Sentry.capture_exception(e) if defined?(Sentry)
    end

    # Depth-first: each child cancels its own children before the parent's step runs end. An item cancelled from its
    # own page ends alone; the parent's node reads it as cancelled when it finishes.
    def cancel_open_child_runs(run)
      WorkflowRun.active.where(parent_step_run_id: run.step_runs.select(:id)).order(:id).find_each do |child|
        cancel(run: child)
      rescue StandardError => e
        Rails.logger.warn("[WorkflowService] Failed to cancel child run ##{child.id} of run ##{run.id}: #{e.message}")
      end
    end

    def cancel_active_step_runs(run)
      run.step_runs.unfinished.find_each do |sr|
        session = sr.terminal_session
        Sessions::Lifecycle.cancel(session) if session
        # Read after the cancel: the session is where a diagnosed reason lives, and
        # cleanup may have just written one.
        sr.mark_cancelled!(diagnosed_reason(session))
      rescue StandardError => e
        Rails.logger.warn("[WorkflowService] Failed to cancel step_run ##{sr.id}: #{e.message}")
      end
    end

    # Fails a run that never started, before admission and without a Temporal
    # execution. Each step carries the message, which is what the run page, the
    # tracker comment and the chat card read; the board task gets it as a comment.
    def fail_on_runner_refusal(run)
      return false if run.runner_id.nil?

      Runners::Interface.resolve_selection!(run)
      false
    rescue Runners::Errors::Refused => e
      failed = run.with_lock do
        next false unless run.pending?

        run.update!(failure_reason: e.reason)
        run.step_runs.with_state(:pending).find_each { |step_run| step_run.mark_failed!(e.message) }
        run.fail_before_start!
        true
      end
      if failed
        record_activity(run, :workflow_failed)
        post_runner_refusal_comment(run, e)
        broadcast_task_updated(run)
      end
      true
    end

    # A run whose team had nobody to take it, or that lacks a required input (#enqueue),
    # ends here, before an execution exists, the way a refused runner's does — after its
    # dispatch is recorded, so the trigger that started it reports the failure.
    def fail_before_start(run)
      return false unless [ TEAM_UNAVAILABLE, MISSING_INPUT ].include?(run.failure_reason)

      failed = run.with_lock do
        next false unless run.pending?

        run.fail_before_start!
        run.update_columns(relay_state: "dispatched", relay_error: nil, updated_at: Time.current)
        true
      end
      if failed
        record_activity(run, :workflow_failed)
        post_failure_comment(run, run.step_runs.with_state(:failed).pick(:error_message) || missing_input_message(run))
        broadcast_task_updated(run)
      end
      true
    end

    def missing_input_message(run)
      return unless run.failure_reason == MISSING_INPUT

      Workflows::RunInputs.missing_message(Workflows::RunInputs.missing_from(run.workflow, run.shared_context["input"]))
    end

    def post_failure_comment(run, message)
      return unless run.board_task_id.present? && message.present?

      run.board_task.task_comments.create!(
        author_type: :system, body: "Run ##{run.id} of workflow \"#{run.workflow.name}\" failed: #{message}"
      )
    rescue StandardError => e
      Rails.logger.warn("[WorkflowService] failure comment for run ##{run.id} not posted: #{e.message}")
    end

    def post_runner_refusal_comment(run, refusal)
      return unless run.board_task_id.present?

      run.board_task.task_comments.create!(
        author_type: :system,
        body: "Run ##{run.id} of workflow \"#{run.workflow.name}\" failed: #{refusal.message}"
      )
    rescue StandardError => e
      Rails.logger.warn("[WorkflowService] Failed to comment on the runner refusal of run ##{run.id}: #{e.message}")
    end

    # A crashed run's leftover steps are marked failed, not cancelled: the run
    # failed, so an unfinished step failed with it. Its session is stopped first
    # so the container is not left running behind a dead run.
    def fail_active_step_runs(run)
      run.step_runs.unfinished.find_each do |sr|
        session = sr.terminal_session
        Sessions::Lifecycle.fail(session) if session && !session.ended?
        sr.mark_failed!(diagnosed_reason(session) || "Run failed while this step was in flight")
      rescue StandardError => e
        Rails.logger.warn("[WorkflowService] Failed to fail step_run ##{sr.id}: #{e.message}")
      end
    end

    # Only a reason worth showing: the generic cancellation text says nothing the
    # step's own `cancelled` state does not already say.
    def diagnosed_reason(session)
      return nil unless session

      message = session.reload.error_message
      return nil if message.blank? || TerminalSession::GENERIC_ERROR_MESSAGES.include?(message)

      message
    rescue StandardError => e
      Rails.logger.warn("[WorkflowService] Failed to read cancellation reason: #{e.message}")
      nil
    end

    def broadcast_task_updated(run)
      return unless run.board_task_id.present?

      run.board_task.board.touch
    rescue StandardError => e
      Rails.logger.warn("[WorkflowService] Failed to broadcast task update for run ##{run.id}: #{e.message}")
    end

    def record_activity(run, event_type)
      return unless run.board_task_id.present?

      board = run.board_task.board
      BoardActivity.create!(
        board: board, board_task: run.board_task, event_type: event_type,
        actor: run.user, actor_type: :system,
        metadata: { workflow_name: run.workflow.name, workflow_run_id: run.id }
      )
      board.touch
    rescue StandardError => e
      Rails.logger.warn("[WorkflowService] Failed to record #{event_type} activity for run ##{run.id}: #{e.message}")
    end
  end
end
