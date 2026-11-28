# frozen_string_literal: true

module Approvals
  # Who may decide an approval. A step run opened with named reviewers carries the
  # resolved list in reviewer_user_ids; one without it (including every approval
  # that was open before reviewers existed) keeps WorkflowRun#controllable_by?.
  module Deciders
    module_function

    def options(project)
      { users: WorkflowTriggers::RunAs.eligible_users(project).order(:name).map { |user| { id: user.id, name: user.name } },
        teams: project.project_teams.map { |team| { id: team.id, name: team.name } } }
    end

    def resolve(project, reviewers)
      entries = Array(reviewers).grep(Hash)
      user_ids = entries.select { |entry| entry["type"] == "user" }.filter_map { |entry| entry["id"] }
      team_ids = entries.select { |entry| entry["type"] == "team" }.filter_map { |entry| entry["id"] }
      member_ids = ProjectTeamMember.where(project_team_id: project.project_teams.where(id: team_ids).select(:id)).pluck(:user_id)
      WorkflowTriggers::RunAs.eligible_users(project).where(id: user_ids + member_ids).pluck(:id).uniq.sort
    end

    def named?(step_run) = step_run.reviewer_user_ids.is_a?(Array)

    # An approval that has not opened yet carries no frozen list, but its step already names
    # reviewers: until it opens, only admins may act on it.
    def named_by_step?(step_run)
      step_run.pending? && step_run.step&.kind_approval? && step_run.step.kind_config["reviewers"].present?
    end

    def may_decide?(step_run, user)
      run = step_run.workflow_run
      return run.controllable_by?(user) unless named?(step_run) || named_by_step?(step_run)
      return false if user.nil?

      company_admin?(run.project, user) ||
        (named?(step_run) && step_run.reviewer_user_ids.include?(user.id) && WorkflowTriggers::RunAs.eligible_users(run.project).exists?(id: user.id))
    end

    def may_act?(step_run, user)
      return may_decide?(step_run, user) if step_run.step&.kind_approval?

      step_run.workflow_run.controllable_by?(user)
    end

    def reviewer_on?(run, user)
      return false if user.nil?

      lists = run.step_runs.where(state: "waiting_input").joins(:step).where(steps: { kind: "approval" })
                 .where.not(reviewer_user_ids: nil).pluck(:reviewer_user_ids)
      lists.any? { |ids| ids.is_a?(Array) && ids.include?(user.id) }
    end

    def awaited_names(step_run)
      return unless named?(step_run)

      users = User.where(id: step_run.reviewer_user_ids).index_by(&:id)
      step_run.reviewer_user_ids.filter_map { |id| users[id]&.then { |user| user.name.presence || user.email } }
    end

    def refusal(step_run)
      return "Only a company admin can decide this approval, and only once it has opened." if named_by_step?(step_run)

      names = awaited_names(step_run)
      return "Only a company admin can decide this approval: none of its reviewers can still decide." if names.blank?

      "Only #{names.join(', ')} or a company admin can decide this approval."
    end

    def portable(kind_config)
      kind_config.except("reviewers", "notify")
    end

    def company_admin?(project, user)
      user.company_memberships.active.find_by(company_id: project.company_id)&.admin? || false
    end
  end
end
