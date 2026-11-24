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

    test "approve and reject answer 404 for a version that is not held" do
      approved = create(:package_version, namespace: @package.namespace, review_state: "approved")

      assert_raises(ActiveRecord::RecordNotFound) { post :approve, params: { id: approved.id } }
      assert_raises(ActiveRecord::RecordNotFound) { post :reject, params: { id: approved.id, note: "x" } }
    end

    test "reject leaves the catalog head alone when an earlier version is approved" do
      PackageVersion.record_public!(@package, "b" * 40)
      CatalogTemplate.new.assign_package(@package, commit_sha: "b" * 40).save!
      newer = Templates::Package.new(definition: @package.definition.merge("version" => @package.version + 1), files: @package.files)
      held = held_version(newer)

      post :reject, params: { id: held.id, note: "no" }

      assert_equal @package.version, CatalogTemplate.find_by!(namespace: @package.namespace, slug: @package.slug).version
    end

    test "a failed service call writes no audit" do
      held = held_version
      CatalogSource.find_by!(namespace: held.namespace).update!(status: "suspended", suspension_reason: "x")

      assert_no_difference -> { Audit.count } do
        post :approve, params: { id: held.id }
      end
    end

    test "a first version shows every file as additions" do
      held = held_version

      get :index

      assert_select "section[data-version='#{held.id}'] .file-diff", minimum: 1
      assert_select "section[data-version='#{held.id}'] .file-diff pre", text: /\A\+ /
    end

    test "a changed file is shown as a line diff and file content is escaped" do
      older = Templates::Package.new(definition: @package.definition, files: @package.files.merge("notes.txt" => "keep\nold line\n"))
      PackageVersion.record_public!(older, "b" * 40)
      newer = Templates::Package.new(definition: @package.definition.merge("version" => older.version + 1),
                                     files: @package.files.merge("notes.txt" => "keep\n<script>new</script>\n"))
      held_version(newer)

      get :index

      assert_select ".file-diff h4 code", text: "notes.txt"
      assert_select ".file-diff pre", text: /- old line/
      assert_select ".file-diff pre", text: %r{\+ <script>new</script>}
      assert_no_match "<script>new</script>", response.body
    end

    test "the queue is limited to 50 held versions and says how many exist" do
      51.times { |n| create(:package_version, namespace: @package.namespace, slug: "bulk-#{n}", review_state: "held") }

      get :index

      assert_select "section[data-version]", 50
      assert_includes response.body, "first 50 of 51"
    end
  end
end
