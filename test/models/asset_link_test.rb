# frozen_string_literal: true

require "test_helper"

class AssetLinkTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @asset = create(:asset, scope: @project, created_by: @user)
    create(:asset_version, asset: @asset, uploaded_by: @user, file: AssetFileUploader.upload(StringIO.new("hello world"), :store))
  end

  def mint(target: @asset, purpose: "Instagram post", ttl: 1.hour, **options)
    AssetLink.mint!(target: target, purpose: purpose, ttl: ttl, created_by: @user, **options)
  end

  def run_asset
    @run_asset ||= create(:workflow_run_asset, workflow_run: create(:workflow_run, project: @project))
  end

  test "only the digest is stored and the URL is shown once" do
    link, url = mint
    token = url.split("/l/").last

    assert_equal 43, token.length
    assert_equal Digest::SHA256.hexdigest(token), link.token_digest
    assert_not_includes AssetLink.connection.select_all("SELECT * FROM asset_links").to_a.to_json, token
    assert_not_includes Audit.where(auditable: link).map(&:audited_changes).to_json, token
    assert_not_includes Audit.where(auditable: link).pluck(:comment).to_json, token
  end

  test "the URL uses the configured host and the /l/ route" do
    _, url = mint

    assert_match %r{\A#{Regexp.escape(Settings.protocol)}://#{Regexp.escape(Settings.domain)}/l/[A-Za-z0-9_-]{43}\z}, url
  end

  test "every link gets its own token" do
    assert_not_equal mint.last, mint.last
  end

  test "lifetime defaults to an hour, is raised to a minute and capped at seven days" do
    freeze_time do
      assert_equal 1.hour.from_now, mint(ttl: nil).first.expires_at
      assert_equal 60.seconds.from_now, mint(ttl: 1).first.expires_at
      assert_equal 7.days.from_now, mint(ttl: 30.days).first.expires_at
    end
  end

  test "the database refuses a lifetime over seven days or an expiry before creation" do
    link, = mint

    assert_raises(ActiveRecord::StatementInvalid) { link.update_columns(expires_at: link.created_at + 8.days) }
    assert_raises(ActiveRecord::StatementInvalid) { link.update_columns(expires_at: link.created_at - 1.second) }
  end

  test "the database refuses a link with no target or with two" do
    link, = mint

    assert_raises(ActiveRecord::StatementInvalid) { link.update_columns(workflow_run_asset_id: run_asset.id) }
    assert_raises(ActiveRecord::StatementInvalid) { link.update_columns(asset_id: nil) }
  end

  test "creating a link is audited without the token" do
    link, = mint
    audit = Audit.find_by!(auditable: link, action: "asset_link.created")

    assert_equal @user, audit.user
    assert_equal @project, audit.associated
  end

  test "find_live finds a live link by its token and nothing else" do
    link, url = mint
    token = url.split("/l/").last

    assert_equal link, AssetLink.find_live(token)
    assert_nil AssetLink.find_live(link.token_digest)
    assert_nil AssetLink.find_live("a" * 43)
    assert_nil AssetLink.find_live("short")
    assert_nil AssetLink.find_live(nil)
    assert_nil AssetLink.find_live([ "x" ])
  end

  test "find_live is nil once expired, revoked, deleted or the asset is soft-deleted" do
    expired, expired_url = mint(ttl: 60)
    revoked, revoked_url = mint
    revoked.revoke!(by: @user)
    other = create(:asset, scope: @project, created_by: @user)
    _, deleted_url = mint(target: other)
    other.soft_delete!

    travel_to 61.seconds.from_now do
      assert_nil AssetLink.find_live(expired_url.split("/l/").last)
    end
    assert_nil AssetLink.find_live(revoked_url.split("/l/").last)
    assert_nil AssetLink.find_live(deleted_url.split("/l/").last)
    assert_equal expired, AssetLink.find_live(expired_url.split("/l/").last)
  end

  test "revoke! is audited once and keeps the first revoker" do
    link, = mint
    other = create(:user, company: @company)

    link.revoke!(by: @user)
    link.revoke!(by: other)

    assert_equal @user, link.reload.revoked_by
    assert_equal 1, Audit.where(auditable: link, action: "asset_link.revoked").count
  end

  test "record_fetch! counts atomically and audits the address" do
    link, = mint
    stale = AssetLink.find(link.id)

    link.record_fetch!(ip: "203.0.113.9")
    stale.record_fetch!(ip: "203.0.113.9")

    assert_equal 2, link.reload.fetch_count
    assert_not_nil link.last_fetched_at
    audit = Audit.where(auditable: link, action: "asset_link.fetched").last
    assert_equal "203.0.113.9", audit.remote_address
  end

  test "a link dies with its asset" do
    link, = mint
    AssetLink.connection.execute("DELETE FROM assets WHERE id = #{@asset.id}")

    assert_not AssetLink.exists?(link.id)
  end

  test "a link dies with its run asset" do
    link, = mint(target: run_asset)
    run_asset.workflow_run.destroy!

    assert_not AssetLink.exists?(link.id)
  end

  test "a deleted asset cannot be linked" do
    @asset.soft_delete!

    assert_raises(ActiveRecord::RecordInvalid) { mint }
  end

  test "an asset of another project cannot be linked from this one" do
    stranger = create(:project, company: @company, owner: @user)
    foreign = create(:asset, scope: stranger, created_by: @user)

    assert_raises(ActiveRecord::RecordInvalid) { mint(target: foreign, project: @project) }
  end

  test "a company asset can be linked from a project of that company, not of another" do
    shared = create(:asset, scope: @company, created_by: @user)
    other_company = create(:company)
    other_project = create(:project, company: other_company, owner: create(:user, company: other_company))

    link, = mint(target: shared, project: @project)

    assert_equal @project, link.project
    assert_raises(ActiveRecord::RecordInvalid) { mint(target: shared, project: other_project) }
  end

  test "a company asset needs a project to be linked" do
    shared = create(:asset, scope: @company, created_by: @user)

    assert_raises(ActiveRecord::RecordInvalid) { mint(target: shared) }
  end

  test "a step run decides the project, and a file outside it is refused" do
    step_run = create(:step_run, workflow_run: create(:workflow_run, project: @project))
    link, = mint(step_run: step_run)

    assert_equal [ @project, step_run ], [ link.project, link.step_run ]

    stranger = create(:project, company: @company, owner: @user)
    foreign = create(:asset, scope: stranger, created_by: @user)
    assert_raises(ActiveRecord::RecordInvalid) { mint(target: foreign, step_run: step_run) }
  end

  test "a run asset of another project cannot be linked" do
    stranger = create(:project, company: @company, owner: @user)
    foreign = create(:workflow_run_asset, workflow_run: create(:workflow_run, project: stranger))

    assert_raises(ActiveRecord::RecordInvalid) { mint(target: foreign, project: @project) }
  end

  test "a given step run decides the project, and a project that disagrees with it is refused" do
    step_run = create(:step_run, workflow_run: create(:workflow_run, project: @project))
    stranger = create(:project, company: @company, owner: @user)

    assert_raises(ArgumentError) { mint(step_run: step_run, project: stranger) }
    assert_equal @project, mint(step_run: step_run, project: @project).first.project
  end

  test "deleting an asset revokes its links for good, and restoring it does not revive them" do
    link, url = mint
    token = url.split("/l/").last

    @asset.soft_delete!

    assert_not_nil link.reload.revoked_at
    assert_nil AssetLink.find_live(token)

    @asset.restore!

    assert_nil AssetLink.find_live(token)
    _, fresh = mint
    assert_not_nil AssetLink.find_live(fresh.split("/l/").last)
  end

  test "only an active asset is linked or served: not one waiting for review, not a dismissed one" do
    %w[pending_review dismissed].each do |status|
      assert_raises(ActiveRecord::RecordInvalid, status) { mint(target: create(:asset, scope: @project, created_by: @user, status: status)) }

      _, url = mint
      @asset.update_columns(status: status)
      assert_nil AssetLink.find_live(url.split("/l/").last), "#{status} asset still served"
      @asset.update_columns(status: "active")
    end
  end

  test "a link outside the project its file belongs to is not served" do
    other = create(:project, company: @company, owner: @user)
    link, url = mint
    link.update_columns(project_id: other.id)

    assert_nil AssetLink.find_live(url.split("/l/").last)
  end

  test "a link whose company no longer matches its file's company is not served" do
    shared = create(:asset, scope: @company, created_by: @user)
    create(:asset_version, asset: shared, uploaded_by: @user, file: AssetFileUploader.upload(StringIO.new("x"), :store))
    link, url = mint(target: shared, project: @project)
    mine, mine_url = mint
    other_company = create(:company)

    link.update_columns(company_id: other_company.id)
    mine.update_columns(company_id: other_company.id)

    assert_nil AssetLink.find_live(url.split("/l/").last)
    assert_nil AssetLink.find_live(mine_url.split("/l/").last)
  end

  test "the purpose is required and shortened to 100 characters" do
    assert_raises(ActiveRecord::RecordInvalid) { mint(purpose: "  ") }
    assert_equal 100, mint(purpose: "x" * 300).first.purpose.length
  end

  test "redact replaces every link URL in a text" do
    _, url = mint

    assert_equal "posted [redacted link] ok", AssetLink.redact("posted #{url} ok")
    assert_equal "[redacted link] and [redacted link]", AssetLink.redact("#{url} and #{mint.last}")
  end

  test "redact reaches into hashes and arrays and leaves everything else alone" do
    _, url = mint

    redacted = AssetLink.redact("a" => [ "x #{url}", { "b" => url }, 3, nil ], "n" => 1)

    assert_equal({ "a" => [ "x [redacted link]", { "b" => "[redacted link]" }, 3, nil ], "n" => 1 }, redacted)
    assert_equal "see https://example.com/share/abc", AssetLink.redact("see https://example.com/share/abc")
    assert_nil AssetLink.redact(nil)
  end

  test "redact also catches the URL-encoded, JSON-escaped and truncated forms" do
    _, url = mint
    token = url.split("/l/").last
    encoded = CGI.escape(url)
    escaped = url.gsub("/", "\\/")

    [ "media_url=#{encoded}&x=1", "media_url=#{encoded.downcase}", "{\"u\":\"#{escaped}\"}", "see #{url[0..-12]}", "/l/#{token}" ].each do |text|
      redacted = AssetLink.redact(text)

      assert_not_includes redacted, token[0, 20], text
      assert_includes redacted, AssetLink::REDACTED
    end
    assert_equal "see https://example.com/l/short", AssetLink.redact("see https://example.com/l/short")
  end

  test "redact reaches the keys of a hash too" do
    _, url = mint

    assert_equal({ AssetLink::REDACTED => 1 }, AssetLink.redact(url => 1))
  end
end
