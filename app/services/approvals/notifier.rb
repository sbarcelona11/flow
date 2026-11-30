# frozen_string_literal: true

module Approvals
  module Notifier
    module_function

    def opened(step_run, timeout_seconds:, on_timeout:)
      User.where(id: step_run.reviewer_user_ids).find_each do |user|
        ApprovalMailer.requested(user, step_run).deliver_later
      end
      SlackNoticeJob.perform_later(step_run.id, step_run.reviewer_user_ids, false)
      return if on_timeout == "skip"

      ReminderJob.set(wait: (timeout_seconds / 2).seconds).perform_later(step_run.id)
    end
  end
end
