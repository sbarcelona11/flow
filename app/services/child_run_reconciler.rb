# frozen_string_literal: true

# Cancels the child runs a parent left behind. A child is started by its parent's Temporal execution, which
# WorkflowService.cancel and the node's own cancel end properly; a Temporal cancel or terminate, a parent timeout, or a
# parent activity that used up its attempts closes the execution without telling the children, and a lost cancel signal
# never reaches the node. Each pass cancels every active child whose parent run has ended or was asked to stop, or whose
# parent execution Temporal reports closed. A child below it goes with it (WorkflowService.cancel cascades), so the next
# pass finds nothing to do. Run from SessionAdmissionReconciler, which already repairs cancellations in flight.
class ChildRunReconciler
  GONE = %i[closed not_found].freeze

  # @return [Integer] how many child runs it cancelled
  def self.run(limit: 100) = new.run(limit: limit)

  def initialize
    @parent_gone = {}
  end

  def run(limit: 100)
    cancelled = 0
    candidates(limit).each do |child|
      next unless orphaned?(child)

      WorkflowService.cancel(run: child)
      cancelled += 1
    rescue StandardError => e
      Rails.logger.warn("[ChildRunReconciler] child run ##{child.id} not cancelled: #{e.class}: #{e.message}")
    end
    Rails.logger.info("[ChildRunReconciler] cancelled #{cancelled} orphaned child run(s)") if cancelled.positive?
    cancelled
  end

  private

  def candidates(limit)
    WorkflowRun.active.where.not(parent_step_run_id: nil).includes(parent_step_run: :workflow_run).order(:id).limit(limit)
  end

  def orphaned?(child)
    parent = child.parent_step_run&.workflow_run
    return true unless parent

    @parent_gone.fetch(parent.id) { @parent_gone[parent.id] = parent_gone?(parent) }
  end

  # An execution Temporal cannot be asked about (:unknown, or Temporal off) is alive: a child is only cancelled on
  # evidence.
  def parent_gone?(parent)
    return true if parent.ended? || parent.stop_requested?

    TemporalService.execution_state(parent.execution_workflow_id).in?(GONE)
  end
end
