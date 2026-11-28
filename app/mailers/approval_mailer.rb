# frozen_string_literal: true

class ApprovalMailer < ApplicationMailer
  def requested(user, step_run)
    prepare(user, step_run)
    mail(to: user.email, subject: "Approval needed: #{@step_name} in #{@workflow_name}")
  end

  def reminder(user, step_run)
    prepare(user, step_run)
    mail(to: user.email, subject: "Reminder: approval needed: #{@step_name} in #{@workflow_name}")
  end

  private

  def prepare(user, step_run)
    run = step_run.workflow_run
    project = run.project
    @user = user
    @step_name = step_run.step.name
    @workflow_name = run.workflow.name
    @run_url = company_project_workflow_run_url(project, run, company_slug: project.company.slug,
                                                              host: Settings.domain, protocol: Settings.protocol)
  end
end
