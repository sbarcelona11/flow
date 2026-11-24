# frozen_string_literal: true

require "test_helper"

class Web::AssetLinksControllerTest < ActionDispatch::IntegrationTest
  CONTENT = "0123456789abcdef"

  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @asset = create(:asset, scope: @project, created_by: @user, name: "clip.txt")
    create(:asset_version, asset: @asset, uploaded_by: @user, content_type: "text/plain",
                           file: AssetFileUploader.upload(StringIO.new(CONTENT), :store))
    @link, @url = AssetLink.mint!(target: @asset, purpose: "Instagram post", ttl: 1.hour, created_by: @user)
    @token = @url.split("/l/").last
  end

  def url_path(token = @token) = public_asset_link_path(token: token)

  def not_found_responses
    expired, expired_url = AssetLink.mint!(target: @asset, purpose: "x", ttl: 60, created_by: @user)
    revoked, revoked_url = AssetLink.mint!(target: @asset, purpose: "x", ttl: 1.hour, created_by: @user)
    revoked.revoke!(by: @user)
    gone = create(:asset, scope: @project, created_by: @user)
    create(:asset_version, asset: gone, uploaded_by: @user, file: AssetFileUploader.upload(StringIO.new("x"), :store))
    _, gone_url = AssetLink.mint!(target: gone, purpose: "x", ttl: 1.hour, created_by: @user)
    gone.soft_delete!

    paths = [ revoked_url, gone_url, "/l/#{'a' * 43}", "/l/short", "/l/#{@token.reverse}" ].map { |u| u.sub(%r{\Ahttps?://[^/]+}, "") }
    results = paths.map { |path| fetch(path) }
    travel_to(expired.expires_at + 1.second) { results << fetch(expired_url.sub(%r{\Ahttps?://[^/]+}, "")) }
    results
  end

  def fetch(path)
    get path
    [ response.status, response.body, response.headers.to_h.except("date", "x-request-id", "x-runtime", "server-timing") ]
  end

  test "serves the raw bytes sandboxed, without a session cookie, and audits the fetch" do
    get url_path

    assert_response :success
    assert_equal CONTENT, response.body
    assert_equal [ "sandbox", "nosniff", nil ], [ response.headers["Content-Security-Policy"], response.headers["X-Content-Type-Options"], response.headers["Set-Cookie"] ]
    assert_equal [ "private, no-store", "no-referrer", "noindex" ],
                 [ response.headers["Cache-Control"], response.headers["Referrer-Policy"], response.headers["X-Robots-Tag"] ]
    assert_includes response.headers["Content-Type"], "text/plain"
    assert_equal CONTENT.bytesize.to_s, response.headers["Content-Length"]
    assert_equal [ 1, "asset_link.fetched" ], [ @link.reload.fetch_count, Audit.last.action ]
    assert_not_nil @link.last_fetched_at
  end

  test "a signed-in visitor gets no cookie either, and the response never depends on the session" do
    user = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(user)

    get url_path

    assert_response :success
    assert_nil response.headers["Set-Cookie"]
  end

  test "HEAD and Range are served" do
    head url_path
    assert_response :success
    assert_equal CONTENT.bytesize.to_s, response.headers["Content-Length"]

    get url_path, headers: { "Range" => "bytes=0-3" }
    assert_response :partial_content
    assert_equal "0123", response.body
    assert_equal "bytes 0-3/#{CONTENT.bytesize}", response.headers["Content-Range"]
    assert_equal "sandbox", response.headers["Content-Security-Policy"]
  end

  test "it serves the current version of the asset" do
    create(:asset_version, asset: @asset, uploaded_by: @user, version: 2, content_type: "text/plain",
                           file: AssetFileUploader.upload(StringIO.new("second"), :store))

    get url_path

    assert_equal "second", response.body
  end

  test "a run asset is served from its own file" do
    run = create(:workflow_run, project: @project)
    run_asset = create(:workflow_run_asset, workflow_run: run, content_type: "image/png", name: "out.png",
                                            file: WorkflowRunAssetUploader.upload(StringIO.new("PNGDATA"), :store))
    _, url = AssetLink.mint!(target: run_asset, purpose: "x", ttl: 1.hour, created_by: @user)

    get url.sub(%r{\Ahttps?://[^/]+}, "")

    assert_response :success
    assert_equal "PNGDATA", response.body
    assert_equal "image/png", response.headers["Content-Type"]
  end

  test "expired, revoked, deleted and unknown links are the same 404" do
    results = not_found_responses

    assert_equal 1, results.uniq.size, results.map(&:last).inspect
    status, body, headers = results.first
    assert_equal [ 404, "" ], [ status, body ]
    assert_equal "sandbox", headers["content-security-policy"]
    assert_nil headers["set-cookie"]
  end

  test "a dead link is not audited as fetched and counts nothing" do
    @link.revoke!(by: @user)

    assert_no_difference -> { Audit.where(action: "asset_link.fetched").count } do
      get url_path
    end
    assert_equal 0, @link.reload.fetch_count
  end

  test "a link whose file is missing from storage is the same 404" do
    @asset.latest_version.file.delete

    get url_path

    assert_equal [ 404, "" ], [ response.status, response.body ]
  end

  test "an asset without a version is the same 404" do
    bare = create(:asset, scope: @project, created_by: @user)
    _, url = AssetLink.mint!(target: bare, purpose: "x", ttl: 1.hour, created_by: @user)

    get url.sub(%r{\Ahttps?://[^/]+}, "")

    assert_equal [ 404, "" ], [ response.status, response.body ]
  end

  test "fetches are limited per address" do
    limits = ActiveSupport::Cache::MemoryStore.new
    store = Web::AssetLinksController.cache_store

    store.stub(:increment, ->(*args, **options) { limits.increment(*args, **options) }) do
      60.times do
        get url_path
        assert_response :success
      end
      get url_path
    end

    assert_response :too_many_requests
  end

  test "one link is limited to 300 fetches an hour whatever the address" do
    limits = ActiveSupport::Cache::MemoryStore.new
    store = Web::AssetLinksController.cache_store
    count = 0

    store.stub(:increment, ->(*args, **options) { limits.increment(*args, **options) }) do
      300.times do |i|
        count += 1
        get url_path, env: { "REMOTE_ADDR" => "10.#{i / 250}.#{i % 250}.1" }
      end
      get url_path, env: { "REMOTE_ADDR" => "10.9.9.9" }
    end

    assert_equal 300, count
    assert_response :too_many_requests
  end

  test "the token reaches no log line, and the request logs a redacted path" do
    buffer = StringIO.new
    previous = [ Rails.logger, ActiveSupport::LogSubscriber.logger ]
    # The "Started GET" line comes from a LogSubscriber, which keeps the logger it was booted with.
    Rails.logger = ActiveSupport::LogSubscriber.logger = ActiveSupport::Logger.new(buffer)
    begin
      get url_path
    ensure
      Rails.logger, ActiveSupport::LogSubscriber.logger = previous
    end

    assert_response :success
    assert_not_includes buffer.string, @token
    assert_includes buffer.string, "/l/redacted"
  end

  test "a request through the router with a redacted-looking path is just another dead link" do
    get "/l/redacted"

    assert_equal [ 404, "" ], [ response.status, response.body ]
  end

  test "the 429 carries the safety headers too" do
    limits = ActiveSupport::Cache::MemoryStore.new
    store = Web::AssetLinksController.cache_store

    store.stub(:increment, ->(*args, **options) { limits.increment(*args, **options) }) do
      61.times { get url_path }
    end

    assert_response :too_many_requests
    assert_equal [ "sandbox", "private, no-store", "noindex" ],
                 response.headers.values_at("Content-Security-Policy", "Cache-Control", "X-Robots-Tag")
    assert_nil response.headers["Set-Cookie"]
  end
end
