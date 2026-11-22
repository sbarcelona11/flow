# frozen_string_literal: true

require "test_helper"

module Web
  module Company
    class CompanyPackagesPolicyTest < ActiveSupport::TestCase
      include CompositeHelper

      setup do
        @company = create(:company)
        @admin = create(:user, :admin, company: @company)
        @publisher = create(:user, :employee, company: @company)
        @member = create(:user, :employee, company: @company)
        @viewer = create(:user, company: @company, membership_role: :viewer)
        enable_company_feature(:workflow_action_steps, @company)
        @version = PackageVersion.create!(company: @company, namespace: @company.slug, slug: "billing", version: 1, kind: "api", name: "Billing",
                                          definition: {}, files: {}, package_digest: "a" * 64, published_by: @publisher)
      end

      def policy_for(user, company: @company)
        CompanyPackagesPolicy.new(BaseContext.new(user, {}, company: company), :company_packages)
      end

      test "every member reads the catalog; a viewer can't take a version out of circulation" do
        [ @admin, @publisher, @member, @viewer ].each do |user|
          assert policy_for(user).index?
          assert policy_for(user).show?
        end
        assert policy_for(@member).withdraw?
        assert_not policy_for(@viewer).withdraw?
        assert_not policy_for(@viewer).revoke?
      end

      test "only a company admin or the publisher manages a version" do
        assert policy_for(@admin).manage?(@version)
        assert policy_for(@publisher).manage?(@version)
        assert_not policy_for(@member).manage?(@version)
        assert_not policy_for(@viewer).manage?(@version)
      end

      test "an admin of another company manages nothing here, and sees nothing" do
        other_company = create(:company)
        outsider = create(:user, :admin, company: other_company)
        enable_company_feature(:workflow_action_steps, other_company)

        assert_not policy_for(outsider).manage?(@version)
        assert_not policy_for(outsider, company: @company).index?
        assert_not policy_for(outsider, company: @company).manage?(@version)
      end

      test "without the feature the catalog is closed" do
        FeatureFlag.find_by!(key: "workflow_action_steps").overrides.destroy_all
        Current.feature_snapshot = nil

        assert_not policy_for(@admin).index?
      end
    end
  end
end
