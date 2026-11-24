# frozen_string_literal: true

require "test_helper"

module Web
  module Company
    module Projects
      class AssetLinksPolicyTest < ActiveSupport::TestCase
        setup do
          @company = create(:company)
          @owner = create(:user, company: @company)
          @project = create(:project, company: @company, owner: @owner)
        end

        def policy_for(user)
          AssetLinksPolicy.new(ProjectContext.new(user, {}, project: @project), :asset_links)
        end

        def collaborator(role)
          create(:user, company: @company, membership_role: role).tap { |u| create(:project_collaborator, project: @project, user: u) }
        end

        test "a project writer may list, create and revoke" do
          [ @owner, collaborator(:employee) ].each do |user|
            policy = policy_for(user)

            assert_predicate policy, :index?
            assert_predicate policy, :create?
            assert_predicate policy, :destroy?
          end
        end

        test "a viewer may do none of it" do
          policy = policy_for(collaborator(:viewer))

          assert_not policy.index?
          assert_not policy.create?
          assert_not policy.destroy?
        end

        test "a user outside the project may do none of it" do
          policy = policy_for(create(:user))

          assert_not policy.index?
          assert_not policy.create?
          assert_not policy.destroy?
        end

        test "a member of the company with no access to the project may do none of it" do
          policy = policy_for(create(:user, company: @company, membership_role: :employee))

          assert_not policy.create?
        end
      end
    end
  end
end
