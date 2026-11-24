# frozen_string_literal: true

require "test_helper"

module Admin
  class CatalogSourcesControllerTest < Admin::ActionControllerTestCase
    setup do
      @admin = create(:user, :super_admin)
      sign_in @admin
    end

    test "a non-admin is sent to the admin login" do
      sign_in create(:user, :with_company)

      get :index

      assert_redirected_to admin_login_path
    end

    test "the list shows status, last error and the held count of each source" do
      source = create(:catalog_source, namespace: "partner-x", last_error: "boom", last_synced_at: 1.hour.ago)
      create(:package_version, namespace: "partner-x", review_state: "held")
      create(:package_version, namespace: "partner-x", review_state: "approved")

      get :index

      assert_response :success
      assert_includes response.body, source.namespace
      assert_includes response.body, "boom"
      assert_select "tr[data-source='partner-x'] td.held-count", text: "1"
    end

    test "the list shows what the last run skipped, escaped" do
      create(:catalog_source, namespace: "partner-x", last_skipped: [ { "identifier" => "partner-x/a", "reason" => "<b>bad</b>" } ])

      get :index

      assert_select "tr[data-source='partner-x'] td.skipped", text: /1 skipped/
      assert_select "tr[data-source='partner-x'] td.skipped li", text: /partner-x\/a: <b>bad<\/b>/
      assert_no_match "<b>bad</b>", response.body
    end

    test "creates a source, records who created it and audits it, and takes verified from the admin form" do
      assert_difference -> { CatalogSource.count } => 1, -> { Audit.count } => 1 do
        post :create, params: { catalog_source: { namespace: "newco", repository: "newco/flow-pack", branch: "main",
                                                  display_name: "NewCo", url: "https://newco.example", owners: "a@x.io, b@x.io",
                                                  verified: "1", review_required: "0" } }
      end

      source = CatalogSource.find_by!(namespace: "newco")
      assert_redirected_to admin_catalog_sources_path
      assert_equal @admin, source.created_by
      assert_equal %w[a@x.io b@x.io], source.owners
      assert source.verified
      assert_not source.review_required
      assert_equal @admin, Audit.last.user
    end

    test "removing verified reaches the catalog at once, without a sync" do
      source = create(:catalog_source, namespace: "partner-x", verified: true, display_name: "Old", last_synced_at: 1.hour.ago)
      CatalogNamespace.create!(name: "partner-x", display_name: "Old", verified: true, owners: [], synced_at: 1.hour.ago)

      patch :update, params: { id: source.id, catalog_source: { verified: "0", display_name: "New", branch: "main", owners: "" } }

      publisher = CatalogNamespace.find_by!(name: "partner-x")
      assert_equal [ false, "New" ], [ publisher.verified, publisher.display_name ]
    end

    test "an invalid repository is rejected with errors" do
      assert_no_difference -> { CatalogSource.count } do
        post :create, params: { catalog_source: { namespace: "newco", repository: "not a repo", branch: "main" } }
      end

      assert_response :unprocessable_content
      assert_includes response.body, "Repository"
    end

    test "namespace and repository are editable before the first sync" do
      source = create(:catalog_source)

      get :edit, params: { id: source.id }
      assert_select "input[name='catalog_source[namespace]']:not([disabled])"

      patch :update, params: { id: source.id, catalog_source: { namespace: "renamed", repository: "acme/other", display_name: "Acme" } }

      assert_redirected_to admin_catalog_sources_path
      assert_equal %w[renamed acme/other Acme], source.reload.attributes.values_at("namespace", "repository", "display_name")
    end

    test "namespace and repository are locked once the source has synced, and an update cannot change them" do
      source = create(:catalog_source, namespace: "locked", repository: "acme/locked", last_commit_sha: "a" * 40)

      get :edit, params: { id: source.id }
      assert_select "input[name='catalog_source[namespace]'][disabled]"

      patch :update, params: { id: source.id, catalog_source: { namespace: "other", repository: "acme/other", branch: "dev" } }

      assert_equal %w[locked acme/locked dev], source.reload.attributes.values_at("namespace", "repository", "branch")
    end

    test "namespace and repository are locked when a version exists" do
      source = create(:catalog_source, namespace: "hasversion")
      create(:package_version, namespace: "hasversion")

      patch :update, params: { id: source.id, catalog_source: { namespace: "other", branch: "main" } }

      assert_equal "hasversion", source.reload.namespace
    end

    test "suspend requires a reason and then suspends through the service" do
      source = create(:catalog_source)

      post :suspend, params: { id: source.id, reason: " " }
      assert_redirected_to admin_catalog_sources_path
      assert_predicate source.reload, :active?

      assert_difference -> { Audit.count }, 1 do
        post :suspend, params: { id: source.id, reason: "leaked a key" }
      end
      assert_predicate source.reload, :suspended?
      assert_equal "leaked a key", source.suspension_reason
    end

    test "reactivate puts a suspended source back" do
      source = create(:catalog_source, status: "suspended", suspension_reason: "x", suspended_at: Time.current)

      post :reactivate, params: { id: source.id }

      assert_predicate source.reload, :active?
    end

    test "the new page renders" do
      get :new

      assert_response :success
      assert_select "input[name='catalog_source[namespace]']"
    end

    test "renaming an unsynced source onto a claimed namespace is refused" do
      source = create(:catalog_source)
      create(:package_version, namespace: "taken")

      patch :update, params: { id: source.id, catalog_source: { namespace: "taken" } }

      assert_response :unprocessable_content
      assert_not_equal "taken", source.reload.namespace
    end

    test "the audit records what changed, including verified" do
      source = create(:catalog_source)

      patch :update, params: { id: source.id, catalog_source: { verified: "1" } }

      assert_equal [ false, true ], Audit.last.audited_changes["verified"]
    end

    test "a revoked held version is not counted" do
      create(:catalog_source, namespace: "partner-y")
      create(:package_version, namespace: "partner-y", review_state: "held")
      create(:package_version, namespace: "partner-y", review_state: "held", revoked_at: Time.current, revocation_kind: "revoked")

      get :index

      assert_select "tr[data-source='partner-y'] td.held-count", text: "1"
    end
  end
end
