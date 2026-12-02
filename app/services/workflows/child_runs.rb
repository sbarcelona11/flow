# frozen_string_literal: true

module Workflows
  # The Rails side of a Run a workflow step: the activities that start, watch, cancel and close the runs the step
  # created. Everything an activity returns is ids and small words, never an input value, an output or a message that
  # quotes either, so nothing from the child lands in Temporal history.
  module ChildRuns
    DISABLED = "Run a workflow steps are not enabled for this company."
    UNSET = "Choose the workflow this step runs."
    NO_REASON = "no reason was recorded."

    module_function

    def start(step_run)
      return ended_result(step_run) if %w[failed skipped cancelled].include?(step_run.state)
      return stopped_start(step_run) if step_run.workflow_run.reload.then { |run| run.stop_requested_at.present? || run.cancelled? }

      reason = BranchGuard.reason(step_run)
      return skip(step_run, reason) if reason

      body = nil
      refusal = start_refusal(step_run) { |found| body = found }
      return fail_start(step_run, refusal) if refusal

      return start_each(step_run, body) if ForEach.present?(step_run.step.kind_config)

      step_run.mark_running! if step_run.pending?
      items = [ item_for(step_run, body, 0, nil) ]
      { "outcome" => nil, "max_parallel" => 1, "items" => items }
    end

    # Whether the loop is to stop starting items and cancel the running ones: after a closed item under fail_fast, and once
    # the cap of the run tree is spent. The cause is recorded on the items (`stop`, `not_started`) because `finish` reads
    # the outcome from there.
    # Called when an item's run goes from pending to running (WorkflowRunStateMachine#start): the body fingerprint of an item
    # is the one its child actually runs with, so an edit made while the loop runs is seen by the items after it. A run that
    # is not the item's own child (a reused or foreign row) leaves the entry as it is.
    # Best effort: a failure here must never undo the start, and the fingerprint taken when the row was created stays.
    def child_started(child)
      step_run = child.parent_step_run
      return unless step_run && step_run.loop_items.is_a?(Array) && child.item_index

      LoopItems.record!(step_run) do |items|
        entry = items[child.item_index]
        entry && entry["run_id"] == child.id && entry["reused_from"].nil? ? { child.item_index => { "body_fingerprint" => BodyFingerprint.of(child.workflow) } } : {}
      end
    rescue StandardError => e
      Rails.logger.warn("[ChildRuns] could not stamp the body of run #{child.id}: #{e.class}")
    end

    def closed(step_run, child_run_id)
      run = step_run.workflow_run.reload
      cancelled = run.stop_requested_at.present? || run.cancelled?
      { "stop" => !cancelled && stop_loop?(step_run, child_run_id), "cancelled" => cancelled }
    end

    def cancel_running(step_run, reason)
      step_run.update_columns(error_message: reason.to_s.first(255)) if step_run.running?
      open_children(step_run).to_a.each { |child| WorkflowService.cancel(run: child) }.size
    end

    # Call it only once every child has closed, or after cancel_running when the run was stopped: a child still open here
    # ends the node "ended running".
    def finish(step_run, stopped: nil)
      return { "outcome" => step_run.state } if %w[completed failed cancelled].include?(step_run.state)
      return cancelled(step_run) if stopped == "cancelled"

      return finish_each(step_run) if ForEach.present?(step_run.step.kind_config)

      child = step_run.child_runs.find_by(item_index: 0)
      return failed(step_run, "#{body_name(step_run)} ended refused: #{step_run.error_message.presence || NO_REASON}") unless child
      return failed(step_run, "#{child.workflow.name} ended #{child.state}: #{reason_of(child).presence || NO_REASON}") unless child.completed?

      collect(step_run, child)
    end

    def start_refusal(step_run)
      step = step_run.step
      run = step_run.workflow_run
      company = run.project.company
      return DISABLED unless Feature.enabled?(:workflow_action_steps, company: company) && Feature.enabled?(:workflow_control_nodes, company: company)
      return UNSET if RunWorkflowCheck.unset?(step)

      errors = RunWorkflowCheck.errors(step)
      return errors.to_sentence if errors.any?

      body = RunWorkflowCheck.body_of(step.workflow, step.kind_config["workflow_id"])
      yield body
      governance_refusal(body) || starter_refusal(run, body)
    end

    def governance_refusal(body)
      Actions::Governance.verify!(body)
      nil
    rescue ActiveRecord::RecordInvalid => e
      e.record.errors.full_messages.to_sentence
    end

    def starter_refusal(run, body)
      user = run.user
      context = ProjectContext.new(user, {}, project: run.project)
      allowed = user && Web::Company::Projects::WorkflowRunsPolicy.new(context, run.project).create? &&
                Workflow.editable_for_project(run.project).exists?(body.id)
      "You can't run #{body.name}, so this step can't start it." unless allowed
    end

    # One child run per item of the snapshot, each created the first time it is asked for. The result names runs and states,
    # never an item or its key; what became of each item is kept on the step run (LoopItems).
    def start_each(step_run, body)
      body_fingerprint = BodyFingerprint.of(body)
      snapshot = LoopItems.snapshot!(step_run, body_fingerprint: body_fingerprint)
      settings = step_run.step.kind_config
      step_run.mark_running! if step_run.pending?
      values, error = input_values(step_run)
      children = step_run.child_runs.index_by(&:item_index)
      noted = {}
      exceeded = nil
      refused_first = nil
      items = snapshot.map do |entry|
        index = entry["index"]
        child = children[index]
        next { "index" => index, "child_run_id" => entry["run_id"], "state" => "reused" } if child.nil? && entry["reused_from"]

        if child.nil? && entry["earlier_run_id"] && (earlier = WorkflowRun.includes(:parent_step_run).find_by(id: entry["earlier_run_id"]))
          if LoopReuse.open?(earlier)
            noted[index] = { "error" => (entry["earlier_other"] ? "Item #{index + 1} was not started because an earlier item is still running." : "Item #{index + 1} is still running from an earlier attempt, so it was not started again.") }
            next { "index" => index, "child_run_id" => nil, "state" => "refused" }
          elsif earlier.completed? && entry["earlier_reusable"]
            noted[index] = { "run_id" => earlier.id, "reused_from" => earlier.parent_step_run_id || step_run.id, "body_fingerprint" => entry["earlier_body_fingerprint"], "error" => nil }
            next { "index" => index, "child_run_id" => earlier.id, "state" => "reused" }
          end
        end
        if child.nil? && refused_first
          noted[index] = { "not_started" => true }
          next { "index" => index, "child_run_id" => nil, "state" => "not_started" }
        end
        if child.nil? && (exceeded ||= Budgets::Ledger.new(step_run).run_verdict)
          noted[index] = { "error" => exceeded.message(:refused_start), "stop" => "budget", "not_started" => true }
          next { "index" => index, "child_run_id" => nil, "state" => "not_started" }
        end

        child ||= create_item_child(step_run, body, entry, values, error)
        unless child.persisted?
          refused_first ||= index if ForEach.on_item_failure(settings) == "fail_fast"
          noted[index] = { "error" => refusal_text(child), "stop" => (refused_first == index ? "fail_fast" : nil) }
          next { "index" => index, "child_run_id" => nil, "state" => "refused" }
        end

        noted[index] = { "run_id" => child.id, "body_fingerprint" => entry["body_fingerprint"] || body_fingerprint, "error" => nil, "stop" => nil, "not_started" => nil }
        { "index" => index, "child_run_id" => child.id, "state" => child.pending? ? "to_start" : "reused" }
      end
      LoopItems.record!(step_run, noted)
      return fail_start(step_run, exceeded.message(:refused_start), category: :budget_exceeded, budget: exceeded) if exceeded && items.none? { |item| item["child_run_id"] }

      { "outcome" => nil, "max_parallel" => ForEach.max_parallel(settings), "items" => items }
    rescue LoopItems::Refused => e
      fail_start(step_run, e.message)
    end

    def create_item_child(step_run, body, entry, values, error)
      return refusal_run(error) if error

      create_child(step_run, body, entry["index"], entry["key"], values.to_h.merge(ForEach::ITEM_INPUT => entry["value"]), nil)
    end

    def finish_each(step_run)
      return failed(step_run, "#{body_name(step_run)} ended refused: #{step_run.error_message.presence || NO_REASON}") unless step_run.loop_items.is_a?(Array)

      items = step_run.loop_items
      runs = LoopItems.runs(step_run)
      missing = CollectedOutput.items!(step_run)
      incomplete = items.reject { |entry| runs[entry["index"]]&.completed? && missing.exclude?(entry["index"]) }
      return complete(step_run) if incomplete.none?

      failed(step_run, failure_message(items, incomplete), category: (:budget_exceeded if items.any? { |entry| entry["stop"] == "budget" }))
    rescue CollectedOutput::TooLarge => e
      failed(step_run, e.message)
    end

    def failure_message(items, incomplete)
      trigger = items.find { |entry| entry["stop"] == "fail_fast" }
      return "#{incomplete.size} of #{items.size} items failed." unless trigger

      stopped = trigger["stopped_rest"] || items.any? { |entry| entry["not_started"] }
      "Item #{trigger['index'] + 1} failed#{', so the rest were stopped' if stopped}."
    end

    def complete(step_run)
      step_run.mark_completed!
      { "outcome" => "completed" }
    end

    def stop_loop?(step_run, child_run_id)
      return false unless ForEach.present?(step_run.step.kind_config) && step_run.loop_items.is_a?(Array)

      return true if step_run.loop_items.any? { |entry| entry["halted"] }

      open = open_children(step_run).index_by(&:item_index)
      closed_child = step_run.child_runs.find_by(id: child_run_id)
      if ForEach.on_item_failure(step_run.step.kind_config) == "fail_fast" && closed_child && (closed_child.failed? || closed_child.cancelled?)
        mark_fail_fast(step_run, closed_child.item_index, open)
        return open.any?
      end
      return false if open.empty?

      exceeded = Budgets::Ledger.new(step_run).run_verdict
      return false unless exceeded

      mark_budget_stop(step_run, exceeded, open)
      true
    end

    def mark_fail_fast(step_run, index, open)
      unstarted = open.select { |_, child| child.pending? }.keys
      cancel_queued(open)
      LoopItems.record!(step_run) do |items|
        if items.any? { |entry| entry["stop"] == "budget" }
          halted = open.any? || items.any? { |entry| entry["halted"] }
          next items.filter_map { |entry| [ entry["index"], { "halted" => halted } ] if entry["stop"] == "budget" }.to_h.merge(unstarted.to_h { |position| [ position, { "not_started" => true } ] }) { |_, a, b| a.merge(b) }
        end

        first = items.find { |entry| entry["stop"] == "fail_fast" }&.fetch("index") || index
        changes = unstarted.to_h { |position| [ position, { "not_started" => true } ] }
        changes.merge(first => { "stop" => "fail_fast", "stopped_rest" => open.any? || items.fetch(first)["stopped_rest"], "halted" => open.any? || items.fetch(first)["halted"] }) { |_, marked, trigger| marked.merge(trigger) }
      end
    end

    # The rows of items that never started are cancelled with the stop, so none is left pending for a workflow that has no
    # running child to cancel.
    def cancel_queued(open)
      open.each_value { |child| WorkflowService.cancel(run: child) if child.pending? }
    end

    def mark_budget_stop(step_run, exceeded, open)
      changes = open.transform_values do |child|
        child.pending? ? { "stop" => "budget", "halted" => true, "not_started" => true, "error" => exceeded.message(:refused_start) } : { "stop" => "budget", "halted" => true }
      end
      LoopItems.record!(step_run, changes)
      cancel_queued(open)
      exceeded.mark_failed(step_run.workflow_run)
    end

    def item_for(step_run, body, index, key)
      child = step_run.child_runs.find_by(item_index: index)
      values, error = input_values(step_run)
      child ||= create_child(step_run, body, index, key, values, error)
      return refused(index, step_run, child) unless child.persisted?

      step_run.update_columns(error_message: nil) if step_run.error_message.present?
      { "index" => index, "child_run_id" => child.id, "state" => child.pending? ? "to_start" : "reused" }
    end

    def create_child(step_run, body, index, key, values = nil, error = nil)
      values, error = input_values(step_run) if values.nil? && error.nil?
      return refusal_run(error) if error

      WorkflowRun.transaction do
        WorkflowService.enqueue(workflow: body, project: step_run.workflow_run.project, user: step_run.workflow_run.user, source: :parent_step,
                                parent_step_run: step_run, item_index: index, item_key: key, inputs: values)
      end
    rescue ActiveRecord::RecordNotUnique
      step_run.child_runs.find_by!(item_index: index)
    end

    def refusal_run(message)
      WorkflowRun.new.tap { |run| run.errors.add(:base, message) }
    end

    def refusal_text(child) = WorkflowService.error_sentence(child).to_s.first(1000)

    def refused(index, step_run, child)
      step_run.update_columns(error_message: refusal_text(child))
      { "index" => index, "child_run_id" => nil, "state" => "refused" }
    end

    # What the node maps onto the body's run inputs, read from the parent run: a literal, a key of the run's context, or a
    # file of a step that finished. Returns [values, nil] or [nil, message]; a message names the input, never its value.
    def input_values(step_run)
      run = step_run.workflow_run
      values = {}
      step_run.step.kind_config["inputs"].to_h.each do |name, binding|
        value, error = binding_value(run, binding)
        return [ nil, "#{name}: #{error}" ] if error

        values[name] = value
      end
      [ values, nil ]
    end

    def binding_value(run, binding)
      return [ nil, "no value is set" ] unless binding.is_a?(Hash)

      if binding.key?("literal")
        [ binding["literal"], nil ]
      elsif binding["context"].is_a?(String)
        value, unreadable = ForEach.context_value(run.shared_context.to_h, binding["context"])
        unreadable ? [ nil, "the context key #{binding['context']} is not available" ] : [ value, nil ]
      elsif binding["output"].is_a?(Hash)
        output_value(run, binding["output"])
      else
        [ nil, "no value is set" ]
      end
    end

    def output_value(run, output)
      ref = InstructionReferences::Ref.new(type: "output", id: output["step"].to_s, name: output["file"].to_s, text: "")
      loaded = Actions::OutputInputs.load(workflow_run: run, refs: [ ref ]).values.first
      loaded.text ? [ loaded.text, nil ] : [ nil, "the file #{output['file']} is not available: #{loaded.reason}" ]
    end

    def collect(step_run, child)
      CollectedOutput.single!(step_run, child)
      step_run.mark_completed!
      { "outcome" => "completed" }
    rescue CollectedOutput::Missing => e
      failed(step_run, e.message)
    end

    def reason_of(child)
      child.failure_reason.presence || child.step_runs.where(state: "failed").order(:id).pick(:error_message).to_s
    end

    def open_children(step_run) = step_run.child_runs.active

    def body_name(step_run)
      Workflow.find_by(id: step_run.step.kind_config["workflow_id"], scope_type: "Project", scope_id: step_run.workflow_run.project_id)&.name || "The workflow"
    end

    def skip(step_run, reason)
      step_run.mark_skipped!(reason)
      { "outcome" => "skipped", "max_parallel" => 1, "items" => [] }
    end

    def fail_start(step_run, message, category: nil, budget: nil)
      budget&.mark_failed(step_run.workflow_run)
      step_run.mark_failed!(message, error_category: category)
      { "outcome" => "failed", "max_parallel" => 1, "items" => [] }
    end

    def failed(step_run, message, category: nil)
      step_run.mark_failed!(message, error_category: category)
      { "outcome" => "failed" }
    end

    def cancelled(step_run)
      step_run.mark_cancelled!
      { "outcome" => "cancelled" }
    end

    def stopped_start(step_run)
      step_run.mark_cancelled!
      ended_result(step_run)
    end

    def ended_result(step_run)
      { "outcome" => step_run.state, "max_parallel" => 1, "items" => [] }
    end

    private_class_method :start_refusal, :governance_refusal, :starter_refusal, :item_for, :start_each, :create_item_child, :finish_each, :complete, :stop_loop?, :mark_fail_fast, :cancel_queued, :mark_budget_stop, :refusal_text, :create_child, :refusal_run, :refused,
                         :input_values, :binding_value, :output_value, :collect, :reason_of, :open_children, :body_name, :skip,
                         :fail_start, :failed, :cancelled, :stopped_start, :ended_result
  end
end
