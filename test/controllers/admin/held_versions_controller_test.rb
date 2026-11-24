# frozen_string_literal: true

require "test_helper"

module Admin
  class HeldVersionsControllerTest < Admin::ActionControllerTestCase
    FIXTURE = Rails.root.join("test/fixtures/files/templates/crm-api")

    setup do
      @admin = create(:user, :super_admin)
      sign_in @admin
      @package = Templates::Package.from_directory(FIXTURE)
      create(:catalog_source, namespace: @package.namespace)
    end

    def held_version(package = @package)
      PackageVersion.record_public!(package, "a" * 40, review_state: "held")
      PackageVersion.find_by!(namespace: package.namespace, slug: package.slug, version: package.version)
    end

    test "a non-admin is sent to the admin login" do
      sign_in create(:user, :with_company)

      get :index

      assert_redirected_to admin_login_path
    end

    test "the queue lists only held versions with their hosts and permissions" do
      held = held_version
      create(:package_version, namespace: "other", slug: "approved-one", review_state: "approved")

      get :index

      assert_response :success
      assert_includes response.body, held.ref
      assert_not_includes response.body, "other/approved-one"
      assert_select "section[data-version='#{held.id}'] .hosts li"
    end

    test "the queue shows a diff against the previous approved version" do
      older = Templates::Package.new(definition: @package.definition.merge("summary" => "Old summary"), files: @package.files)
      PackageVersion.record_public!(older, "b" * 40)
      newer = Templates::Package.new(definition: @package.definition.merge("version" => older.version + 1), files: @package.files)
      held_version(newer)

      get :index

      assert_response :success
      assert_select "section .diff", text: /Old summary/
    end

    test "approve promotes the version and audits it" do
      held = held_version

      assert_difference -> { Audit.count }, 1 do
        post :approve, params: { id: held.id }
      end

      assert_redirected_to admin_held_versions_path
      assert_equal "approved", held.reload.review_state
      assert_equal @admin, held.reviewed_by
      assert CatalogTemplate.exists?(namespace: held.namespace, slug: held.slug)
    end

    test "reject needs a note" do
      held = held_version

      post :reject, params: { id: held.id, note: "" }
      assert_equal "held", held.reload.review_state

      post :reject, params: { id: held.id, note: "asks for too much" }
      assert_equal "rejected", held.reload.review_state
      assert_equal "asks for too much", held.review_note
      assert_not CatalogTemplate.exists?(namespace: held.namespace, slug: held.slug)
    end

    test "approving a version of a suspended source is refused with a message" do
      held = held_version
      CatalogSource.find_by!(namespace: held.namespace).update!(status: "suspended", suspension_reason: "x")

      post :approve, params: { id: held.id }

      assert_redirected_to admin_held_versions_path
      assert_equal "held", held.reload.review_state
    end
  end
end
