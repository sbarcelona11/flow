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

      step_run.mark_running! if step_run.pending?
      items = [ item_for(step_run, body, 0, nil) ]
      { "outcome" => nil, "max_parallel" => 1, "items" => items }
    end

    def closed(step_run, _child_run_id)
      run = step_run.workflow_run.reload
      { "stop" => false, "cancelled" => run.stop_requested_at.present? || run.cancelled? }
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

    def item_for(step_run, body, index, key)
      child = step_run.child_runs.find_by(item_index: index)
      child ||= create_child(step_run, body, index, key)
      return refused(index, step_run, child) unless child.persisted?

      step_run.update_columns(error_message: nil) if step_run.error_message.present?
      { "index" => index, "child_run_id" => child.id, "state" => child.pending? ? "to_start" : "reused" }
    end

    def create_child(step_run, body, index, key)
      values, error = input_values(step_run)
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

    def refused(index, step_run, child)
      step_run.update_columns(error_message: WorkflowService.error_sentence(child).to_s.first(1000))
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
      binding = binding.to_h
      if binding.key?("literal")
        [ binding["literal"], nil ]
      elsif binding.key?("context")
        [ run.shared_context.to_h.dig(*binding["context"].split(".")), nil ]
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

    def fail_start(step_run, message)
      step_run.mark_failed!(message)
      { "outcome" => "failed", "max_parallel" => 1, "items" => [] }
    end

    def failed(step_run, message)
      step_run.mark_failed!(message)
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

    private_class_method :start_refusal, :governance_refusal, :starter_refusal, :item_for, :create_child, :refusal_run, :refused,
                         :input_values, :binding_value, :output_value, :collect, :reason_of, :open_children, :body_name, :skip,
                         :fail_start, :failed, :cancelled, :stopped_start, :ended_result
  end
end
