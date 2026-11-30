# frozen_string_literal: true

module Approvals
  class SlackNoticeJob < ApplicationJob
    queue_as :default

    def perform(step_run_id, user_ids, reminder)
      step_run = StepRun.find_by(id: step_run_id)
      return unless step_run&.waiting_input? && step_run.decision.nil?

      SlackNotice.deliver(step_run, user_ids: user_ids, reminder: reminder)
    end
  end
end
