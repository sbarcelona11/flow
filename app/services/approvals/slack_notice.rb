# frozen_string_literal: true

module Approvals
  # The review notice as a Slack direct message, for reviewers who linked their Slack account in
  # the company's own Slack install. Notify-only and best effort: the email is the guaranteed
  # channel, so a Slack problem is logged and skipped. The text is fixed; only the workflow and
  # step names go in, escaped, and no run data.
  module SlackNotice
    CLAIM_TTL = 1.day

    module_function

    def deliver(step_run, user_ids:, reminder: false)
      project = step_run.workflow_run.project
      text = message(step_run, reminder: reminder)
      Array(user_ids).count do |user_id|
        notify(step_run, project, user_id, text, reminder)
      rescue StandardError => e
        Rails.logger.warn("[Approvals::SlackNotice] step run ##{step_run.id}: #{e.class}")
        false
      end
    end

    def notify(step_run, project, user_id, text, reminder)
      return false unless claim(step_run, user_id, reminder)

      ChatIdentity.where(provider: Chat::SlackProvider::KEY, user_id: user_id).order(:id).each do |identity|
        integration = Slack::InstallResolver.call(company_id: project.company_id, team_id: identity.workspace_id)
        next unless integration

        return Slack::Notifier.post(integration: integration, channel: identity.external_user_id, text: text)&.ok? || false
      end
      false
    end

    def claim(step_run, user_id, reminder)
      Rails.cache.write("approvals:slack_notice:#{step_run.id}:#{reminder ? 'reminder' : 'opened'}:#{user_id}", true,
                        unless_exist: true, expires_in: CLAIM_TTL)
    end

    def message(step_run, reminder:)
      run = step_run.workflow_run
      project = run.project
      url = Rails.application.routes.url_helpers.company_project_workflow_run_url(
        project, run, company_slug: project.company.slug, host: Settings.domain, protocol: Settings.protocol
      )
      workflow = escape(run.workflow.name)
      step = escape(step_run.step.name)
      if reminder
        "Reminder: #{workflow} is still waiting for your review at #{step}. #{url}"
      else
        "#{workflow} is waiting for your review at #{step}. #{url}"
      end
    end

    def escape(name)
      name.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
    end
  end
end
