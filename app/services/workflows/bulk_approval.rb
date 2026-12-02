# frozen_string_literal: true

module Workflows
  # Approves the ticked items of a For each's review list. Every requested approval is looked up in the same listing the
  # page shows (ApprovalReview.entries), never by a free id, and is decided through the single-approval path.
  module BulkApproval
    MAX_ITEMS = ApprovalReview::MAX_ENTRIES
    NOT_LISTED = "not listed".freeze
    CHANGED = "changed since you opened the list".freeze
    ALREADY_DECIDED = "already decided".freeze
    FAILED = "could not be approved".freeze

    TooMany = Class.new(StandardError)

    module_function

    def call(step_run:, user:, items:, note: nil)
      raise TooMany, "Approve at most #{MAX_ITEMS} items at a time." if items.size > MAX_ITEMS

      listed = ApprovalReview.entries(step_run).to_h { |index, approval| [ approval.id.to_s, [ index, approval ] ] }
      keys = step_run.loop_items.to_a.to_h { |entry| [ entry["index"], entry["key"].to_s.truncate(LoopSummary::KEY_MAX) ] }
      result = { approved: 0, skipped: [] }
      seen = Set.new
      items.each_with_index do |item, position|
        id = item[:approval_step_run_id].to_s
        index, approval = listed[id]
        reason = approval && !seen.add?(id) ? ALREADY_DECIDED : decide(approval, item[:token], user, bulk_note(position, items.size, note))
        if reason
          result[:skipped] << { index: index, key: index && keys[index], reason: reason }
        else
          result[:approved] += 1
        end
      end
      result
    end

    def decide(approval, token, user, note)
      return NOT_LISTED unless approval
      return CHANGED unless ActiveSupport::SecurityUtils.secure_compare(ApprovalReview.token(approval), token.to_s)

      outcome = WorkflowService.resolve_approval(step_run: approval, user: user, decision: :approve, note: note)
      return if outcome[:ok]

      outcome[:error] == WorkflowService::APPROVAL_RESOLVED ? ALREADY_DECIDED : outcome[:error]
    rescue StandardError => e
      Rails.error.report(e, handled: true, context: { approval_step_run_id: approval&.id })
      FAILED
    end

    def bulk_note(position, total, note)
      [ "approved in bulk (#{position + 1} of #{total})", note.presence ].compact.join(": ")
    end

    private_class_method :decide, :bulk_note
  end
end
