# frozen_string_literal: true

require "test_helper"

module Web
  module Company
    module Projects
      class TemplateInstallUpgradesPolicyTest < ActiveSupport::TestCase
        setup do
          @company = create(:company)
          @owner = create(:user, company: @company)
          @project = create(:project, company: @company, owner: @owner)
          @viewer = create(:user, company: @company, membership_role: :viewer)
          @project.add_collaborator(@viewer)
        end

        def policy_for(user, session: :web)
          user_session = session == :web ? UserSession.start!(user: user) : session
          TemplateInstallUpgradesPolicy.new(ProjectContext.new(user, {}, project: @project, user_session: user_session), :template_install_upgrades)
        end

        test "only a writer in their own live web session sees or applies an upgrade" do
          assert policy_for(@owner).new?
          assert policy_for(@owner).create?
          assert_not policy_for(@viewer).new?
          assert_not policy_for(@viewer).create?
          assert_not policy_for(@owner, session: nil).create?
          assert_not policy_for(@owner, session: UserSession.start!(user: @owner, impersonator: @viewer)).create?
        end
      end
    end
  end
end
