# frozen_string_literal: true

module Approvals
  class ReminderJob < ApplicationJob
    queue_as :default

    def perform(step_run_id)
      step_run = StepRun.find_by(id: step_run_id)
      return unless step_run&.waiting_input? && step_run.decision.nil?

      reviewers = User.where(id: step_run.reviewer_user_ids).select { |user| Deciders.may_decide?(step_run, user) }
      reviewers.each { |user| ApprovalMailer.reminder(user, step_run).deliver_later }
      SlackNoticeJob.perform_later(step_run.id, reviewers.map(&:id), true) if reviewers.any?
    end
  end
end
