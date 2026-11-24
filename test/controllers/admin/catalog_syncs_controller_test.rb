# frozen_string_literal: true

require "test_helper"

module Admin
  class CatalogSyncsControllerTest < Admin::ActionControllerTestCase
    test "the index summarises partner sources and held versions" do
      sign_in create(:user, :super_admin)
      create(:catalog_source)
      create(:package_version, review_state: "held")

      get :index

      assert_response :success
      assert_includes response.body, "Partner sources</a>: 1"
      assert_includes response.body, "held versions</a>: 1"
    end

    test "the held count leaves out revoked and private versions" do
      sign_in create(:user, :super_admin)
      create(:package_version, review_state: "held")
      create(:package_version, review_state: "held", revoked_at: Time.current, revocation_kind: "revoked")
      create(:package_version, :company, review_state: "held")

      get :index

      assert_includes response.body, "held versions</a>: 1"
    end
  end
end
