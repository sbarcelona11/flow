# frozen_string_literal: true

module Workflows
  # Approves the ticked items of a For each's review list. Every requested approval is looked up in the same listing the
  # page shows (ApprovalReview.entries), never by a free id, and is decided through the single-approval path.
  module BulkApproval
    MAX_ITEMS = ApprovalReview::MAX_ENTRIES
    NOT_LISTED = "not listed"
    CHANGED = "changed since you opened the list"
    ALREADY_DECIDED = "already decided"
    STOPPING = "run is stopping"
    FAILED = "could not be approved"
    CLOSED_STATES = %w[completed failed skipped cancelled].freeze

    TooMany = Class.new(StandardError)

    module_function

    def call(step_run:, user:, items:, note: nil)
      raise TooMany, "Approve at most #{MAX_ITEMS} items at a time." if items.size > MAX_ITEMS

      listed = ApprovalReview.entries(step_run).to_h { |index, approval| [ approval.id.to_s, [ index, approval ] ] }
      closed = closed_children_approvals(step_run, items.map { |item| item[:approval_step_run_id].to_s } - listed.keys)
      keys = step_run.loop_items.to_a.to_h { |entry| [ entry["index"], entry["key"].to_s.truncate(LoopSummary::KEY_MAX) ] }
      parent_stopping = step_run.workflow_run.stopped?
      result = { approved: 0, skipped: [] }
      approved_ids = Set.new
      items.each_with_index do |item, position|
        id = item[:approval_step_run_id].to_s
        index, approval = listed[id] || closed[id]
        reason = if approved_ids.include?(id) then ALREADY_DECIDED
        elsif parent_stopping && approval then STOPPING
        else decide(approval, listed.key?(id), item[:token], user, bulk_note(position, items.size, note))
        end
        if reason
          result[:skipped] << { index: index, key: index && keys[index], reason: reason }
        else
          approved_ids << id
          result[:approved] += 1
        end
      end
      result
    end

    def decide(approval, listed, token, user, note)
      return NOT_LISTED unless approval
      return closed_reason(approval) unless listed
      return STOPPING if approval.workflow_run.stopped?
      return CHANGED unless ActiveSupport::SecurityUtils.secure_compare(ApprovalReview.token(approval), token.to_s)

      outcome = WorkflowService.resolve_approval(step_run: approval, user: user, decision: :approve, note: note)
      return if outcome[:ok]

      outcome[:error] == WorkflowService::APPROVAL_RESOLVED ? ALREADY_DECIDED : outcome[:error]
    rescue StandardError => e
      Rails.error.report(e, handled: true, context: { approval_step_run_id: approval&.id })
      FAILED
    end

    # Approval step runs of the parent's own children (same project) that are not in the listing because they are no
    # longer open: keyed by id, with the item index. Anything else stays unknown.
    def closed_children_approvals(step_run, ids)
      ids = ids.grep(/\A\d+\z/)
      return {} if ids.empty? || !step_run.loop_items.is_a?(Array)

      project_id = step_run.workflow_run.project_id
      children = LoopItems.runs(step_run).select { |_index, run| run.project_id == project_id }
      by_run = children.to_h { |index, run| [ run.id, index ] }
      StepRun.where(id: ids, workflow_run_id: by_run.keys).includes(:step, :workflow_run)
             .select { |candidate| candidate.approval? && (candidate.decision.present? || CLOSED_STATES.include?(candidate.state.to_s)) }
             .to_h { |candidate| [ candidate.id.to_s, [ by_run.fetch(candidate.workflow_run_id), candidate ] ] }
    end

    def closed_reason(approval) = approval.workflow_run.stopped? ? STOPPING : ALREADY_DECIDED

    def bulk_note(position, total, note)
      [ "approved in bulk (#{position + 1} of #{total})", note.presence ].compact.join(": ")
    end

    private_class_method :decide, :closed_children_approvals, :closed_reason, :bulk_note
  end
end
