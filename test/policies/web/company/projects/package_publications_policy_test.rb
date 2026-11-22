# frozen_string_literal: true

require "test_helper"

module Web
  module Company
    module Projects
      class PackagePublicationsPolicyTest < ActiveSupport::TestCase
        include CompositeHelper

        setup do
          @company = create(:company)
          @owner = create(:user, :employee, company: @company)
          @project = create(:project, company: @company, owner: @owner)
          @viewer = create(:user, company: @company, membership_role: :viewer)
          @project.add_collaborator(@viewer)
          @stranger = create(:user, :employee, company: @company)
          enable_company_feature(:workflow_action_steps, @company)
        end

        def policy_for(user, session: :web)
          user_session = session == :web ? UserSession.start!(user: user) : session
          PackagePublicationsPolicy.new(ProjectContext.new(user, {}, project: @project, user_session: user_session), :package_publications)
        end

        test "a project writer in their own live web session publishes" do
          assert policy_for(@owner).new?
          assert policy_for(@owner).create?
        end

        test "an impersonated session, a missing session or an ended one never publishes, though the list may be read" do
          impersonated = UserSession.start!(user: @owner, impersonator: @viewer)
          ended = UserSession.start!(user: @owner).tap { |session| session.update_columns(revoked_at: Time.current) }

          [ impersonated, nil, ended ].each do |session|
            assert_not policy_for(@owner, session: session).create?
            assert policy_for(@owner, session: session).new?
          end
        end

        test "a viewer, and someone outside the project, can neither list nor publish" do
          assert_not policy_for(@viewer).new?
          assert_not policy_for(@viewer).create?
          assert_not policy_for(@stranger).new?
          assert_not policy_for(@stranger).create?
        end

        test "without the feature nobody publishes" do
          FeatureFlag.find_by!(key: "workflow_action_steps").overrides.destroy_all
          Current.feature_snapshot = nil

          assert_not policy_for(@owner).new?
          assert_not policy_for(@owner).create?
        end
      end
    end
  end
end
