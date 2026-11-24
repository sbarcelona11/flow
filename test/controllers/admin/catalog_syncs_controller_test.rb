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
  end
end
