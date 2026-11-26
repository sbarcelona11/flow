# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::AssetLinksControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    @asset = create(:asset, scope: @project, created_by: @user, name: "clip.txt")
    create(:asset_version, asset: @asset, uploaded_by: @user, content_type: "text/plain",
                           file: AssetFileUploader.upload(StringIO.new("0123456789"), :store))
  end

  def create_link(asset = @asset, **params)
    post company_project_asset_asset_links_path(@project, asset, company_slug: @project.company.slug), params: { purpose: "Instagram post", **params }, as: :json
  end

  def public_path(url) = url.sub(%r{\Ahttps?://[^/]+}, "")

  test "a writer creates a link and gets the URL once, and index never contains it" do
    sign_in_as(@user)

    assert_difference -> { AssetLink.count }, 1 do
      create_link ttl_seconds: 600
    end

    assert_response :created
    body = response.parsed_body
    link = AssetLink.last
    assert_match %r{/l/[A-Za-z0-9_-]{43}\z}, body["url"]
    assert_equal [ link.id, "Instagram post" ], [ body["link"]["id"], body["link"]["purpose"] ]
    assert_in_delta 10.minutes.from_now, link.expires_at, 5
    assert_equal [ @user, @project ], [ link.created_by, link.project ]
    assert_equal 1, Audit.where(auditable: link, action: "asset_link.created").count

    get company_project_asset_asset_links_path(@project, @asset), as: :json

    assert_response :success
    assert_equal [ link.id ], response.parsed_body["links"].pluck("id")
    assert_not_includes response.body, body["url"].split("/l/").last
    assert_not_includes response.body, "token"
    assert_not_includes response.body, "url"
  end

  test "the created link serves the file, and revoking stops it at once" do
    sign_in_as(@user)
    create_link
    url = response.parsed_body["url"]
    link_id = response.parsed_body["link"]["id"]

    get public_path(url)
    assert_response :success
    assert_equal "0123456789", response.body

    delete company_project_asset_asset_link_path(@project, @asset, link_id, company_slug: @project.company.slug), as: :json
    assert_response :no_content
    assert_not_nil AssetLink.find(link_id).revoked_at
    assert_equal [ @user, 1 ], [ AssetLink.find(link_id).revoked_by, Audit.where(auditable_id: link_id, action: "asset_link.revoked").count ]

    get public_path(url)
    assert_response :not_found
    assert_equal "", response.body
  end

  test "index lists only live links of this asset" do
    sign_in_as(@user)
    live, = AssetLink.mint!(target: @asset, purpose: "live", ttl: 1.hour, created_by: @user)
    revoked, = AssetLink.mint!(target: @asset, purpose: "revoked", ttl: 1.hour, created_by: @user)
    revoked.revoke!(by: @user)
    AssetLink.mint!(target: create(:asset, scope: @project, created_by: @user), purpose: "other asset", ttl: 1.hour, created_by: @user)

    get company_project_asset_asset_links_path(@project, @asset), as: :json

    assert_equal [ live.id ], response.parsed_body["links"].pluck("id")
  end

  test "a viewer can't create, list or revoke" do
    viewer = create(:user, :onboarding_completed, company: @company, membership_role: :viewer, password: AuthHelper::TEST_PASSWORD)
    create(:project_collaborator, project: @project, user: viewer)
    link, = AssetLink.mint!(target: @asset, purpose: "x", ttl: 1.hour, created_by: @user)
    sign_in_as(viewer)

    assert_no_difference -> { AssetLink.count } do
      create_link
    end
    assert_response :redirect
    get company_project_asset_asset_links_path(@project, @asset), as: :json
    assert_response :redirect
    delete company_project_asset_asset_link_path(@project, @asset, link), as: :json

    assert_response :redirect
    assert_nil link.reload.revoked_at
  end

  test "signed out, nothing is created" do
    assert_no_difference -> { AssetLink.count } do
      create_link
    end

    assert_redirected_to login_path
  end

  test "an asset of another project is a 404 and no link is created" do
    stranger = create(:project, company: @company, owner: @user)
    foreign = create(:asset, scope: stranger, created_by: @user)
    sign_in_as(@user)

    assert_no_difference -> { AssetLink.count } do
      create_link foreign
    end
    assert_response :not_found
  end

  test "a project of another company is out of reach" do
    other_company = create(:company)
    other_owner = create(:user, :onboarding_completed, company: other_company)
    other_project = create(:project, company: other_company, owner: other_owner)
    foreign = create(:asset, scope: other_project, created_by: other_owner)
    sign_in_as(@user)

    assert_no_difference -> { AssetLink.count } do
      post company_project_asset_asset_links_path(other_project, foreign), params: { purpose: "x" }, as: :json
      assert_response :not_found
      create_link foreign
      assert_response :not_found
    end
  end

  test "a link of another asset cannot be revoked through this one" do
    other = create(:asset, scope: @project, created_by: @user)
    link, = AssetLink.mint!(target: other, purpose: "x", ttl: 1.hour, created_by: @user)
    sign_in_as(@user)

    delete company_project_asset_asset_link_path(@project, @asset, link), as: :json

    assert_response :not_found
    assert_nil link.reload.revoked_at
  end

  test "a deleted asset cannot be linked" do
    @asset.soft_delete!
    sign_in_as(@user)

    assert_no_difference -> { AssetLink.count } do
      create_link
    end
    assert_response :not_found
  end

  test "a blank purpose is refused" do
    sign_in_as(@user)

    create_link purpose: " "

    assert_response :unprocessable_content
    assert_equal 0, AssetLink.count
  end

  test "creating is limited to 20 a minute per person" do
    limits = ActiveSupport::Cache::MemoryStore.new
    store = Web::Company::Projects::AssetLinksController.cache_store
    sign_in_as(@user)

    store.stub(:increment, ->(*args, **options) { limits.increment(*args, **options) }) do
      20.times do
        create_link
        assert_response :created
      end
      create_link
    end

    assert_response :too_many_requests
  end

  test "links minted from another project for a company file are neither listed nor revocable here" do
    company_asset = create(:asset, scope: @company, created_by: @user)
    create(:asset_version, asset: company_asset, uploaded_by: @user, file: AssetFileUploader.upload(StringIO.new("x"), :store))
    project_b = create(:project, company: @company, owner: @user)
    link_a, = AssetLink.mint!(target: company_asset, project: @project, purpose: "from A", ttl: 1.hour, created_by: @user)
    link_b, = AssetLink.mint!(target: company_asset, project: project_b, purpose: "from B", ttl: 1.hour, created_by: @user)
    sign_in_as(@user)

    get company_project_asset_asset_links_path(project_b, company_asset), as: :json
    assert_equal [ link_b.id ], response.parsed_body["links"].pluck("id")

    delete company_project_asset_asset_link_path(project_b, company_asset, link_a), as: :json
    assert_response :not_found
    assert_nil link_a.reload.revoked_at
  end
end
