# frozen_string_literal: true

# Cancels the child runs a parent left behind. A child is started by its parent's Temporal execution, which
# WorkflowService.cancel and the node's own cancel end properly; a Temporal cancel or terminate, a parent timeout, or a
# parent activity that used up its attempts closes the execution without telling the children, and a lost cancel signal
# never reaches the node. Each pass cancels every active child whose parent run has ended or was asked to stop, or whose
# parent execution Temporal reports closed. A child below it goes with it (WorkflowService.cancel cascades), so the next
# pass finds nothing to do. Run from SessionAdmissionReconciler, which already repairs cancellations in flight.
class ChildRunReconciler
  GONE = %i[closed not_found].freeze
  ENDED_STATES = %w[completed failed cancelled].freeze

  # @return [Integer] how many child runs it cancelled
  def self.run(limit: 100) = new.run(limit: limit)

  def run(limit: 100)
    cancelled = cancel_all(decided_by_the_database(limit)) + cancel_all(decided_by_temporal(limit))
    Rails.logger.info("[ChildRunReconciler] cancelled #{cancelled} orphaned child run(s)") if cancelled.positive?
    cancelled
  end

  private

  def cancel_all(children)
    children.sum do |child|
      WorkflowService.cancel(run: child)
      1
    rescue StandardError => e
      Rails.logger.warn("[ChildRunReconciler] child run ##{child.id} not cancelled: #{e.class}: #{e.message}")
      0
    end
  end

  def active_children = WorkflowRun.active.where.not(parent_step_run_id: nil)

  # The parent ended or was asked to stop (or is gone): decided in SQL, before any limit, so children of live parents
  # never crowd an orphan out of the batch.
  def decided_by_the_database(limit)
    active_children
      .joins("LEFT JOIN step_runs parent_nodes ON parent_nodes.id = workflow_runs.parent_step_run_id " \
             "LEFT JOIN workflow_runs parents ON parents.id = parent_nodes.workflow_run_id")
      .where("parents.id IS NULL OR parents.state IN (?) OR parents.stop_requested_at IS NOT NULL", ENDED_STATES)
      .order(:id).limit(limit).to_a
  end

  # The live parents, each asked about once. An execution Temporal cannot be asked about (:unknown, or Temporal off) is
  # alive: a child is only cancelled on evidence.
  def decided_by_temporal(limit)
    gone = live_parents.select { |parent| TemporalService.execution_state(parent.execution_workflow_id).in?(GONE) }
    return [] if gone.empty?

    active_children.where(parent_step_run_id: StepRun.where(workflow_run_id: gone.map(&:id)).select(:id)).order(:id).limit(limit).to_a
  end

  def live_parents
    WorkflowRun.active.not_stop_requested
               .where(id: StepRun.where(id: active_children.select(:parent_step_run_id)).select(:workflow_run_id))
  end
end
