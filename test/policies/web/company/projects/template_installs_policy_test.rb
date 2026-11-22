# frozen_string_literal: true

require "test_helper"

module Web
  module Company
    module Projects
      class TemplateInstallsPolicyTest < ActiveSupport::TestCase
        setup do
          @company = create(:company)
          @owner = create(:user, company: @company)
          @project = create(:project, company: @company, owner: @owner)
          @viewer = create(:user, company: @company, membership_role: :viewer)
          @project.add_collaborator(@viewer)
        end

        def policy_for(user, session: :web)
          user_session = session == :web ? UserSession.start!(user: user) : session
          TemplateInstallsPolicy.new(ProjectContext.new(user, {}, project: @project, user_session: user_session), :template_installs)
        end

        test "anyone on the project sees the checklist; only a writer in their own web session approves what it waits for" do
          assert policy_for(@viewer).show?
          assert policy_for(@owner).approve?
          assert_not policy_for(@viewer).approve?
          assert_not policy_for(@owner, session: nil).approve?
          assert_not policy_for(@owner, session: UserSession.start!(user: @owner, impersonator: @viewer)).approve?
        end

        test "only a writer in their own web session uninstalls" do
          assert policy_for(@owner).destroy?
          assert_not policy_for(@viewer).destroy?
          assert_not policy_for(@owner, session: nil).destroy?
          assert_not policy_for(@owner, session: UserSession.start!(user: @owner, impersonator: @viewer)).destroy?
        end
      end
    end
  end
end
