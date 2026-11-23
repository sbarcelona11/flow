# frozen_string_literal: true

require "test_helper"

# A revoked package version disables what every install of it created, in every project that has one (C15).
class Packages::RevocationSweepJobTest < ActiveJob::TestCase
  include PackageUpgradeHelper

  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
    @session = UserSession.start!(user: @user)
    @v1 = record_version(px(1))
    @first = create(:project, company: @company, owner: @user)
    @second = create(:project, company: @company, owner: @user)
    @installs = [ @first, @second ].map { |project| install_px(@v1, project: project, session: @session) }
    @third = create(:project, company: @company, owner: @user)
    @v2_install = install_px(record_version(px(2)), project: @third, session: @session)
  end

  def rows(install)
    [ ApiConnector, ApiOperation, ModuleDefinition ].flat_map { |model| model.where(template_install: install).to_a }
  end

  test "revoking v1 disables v1's rows in both projects, audits each install, and leaves v2's" do
    @v1.revoke!(kind: "revoked", reason: "leaks data", by: @user)

    Packages::RevocationSweepJob.perform_now([ @v1.id ])

    @installs.each do |install|
      assert_equal 4, rows(install).size
      assert rows(install).all? { |row| !row.enabled? && row.package_revoked_at.present? }
      audit = Audit.find_by!(auditable: install, action: "package.revoked")
      assert_equal [ install.project, "acme/px-api@1", "leaks data", { "ApiConnector" => 1, "ApiOperation" => 2, "ModuleDefinition" => 1, "MCPServer" => 0 } ],
                   [ audit.associated, audit.audited_changes["ref"], audit.audited_changes["reason"], audit.audited_changes["disabled"] ]
    end
    assert rows(@v2_install).all? { |row| row.enabled? && row.package_revoked_at.nil? }
  end

  test "revoking a version also disables the MCP servers its installs brought" do
    server = create(:mcp_server, scope: @first, template_install: @installs.first)
    other = create(:mcp_server, scope: @third, template_install: @v2_install)
    @v1.revoke!(kind: "revoked", reason: "leaks data", by: @user)

    Packages::RevocationSweepJob.perform_now([ @v1.id ])

    assert_equal [ false, true ], [ server.reload.enabled, server.package_revoked? ]
    assert_equal 1, Audit.find_by!(auditable: @installs.first, action: "package.revoked").audited_changes.dig("disabled", "MCPServer")
    assert_equal [ true, false ], [ other.reload.enabled, other.package_revoked? ]
  end

  test "a sweep that fails part way is queued again" do
    @v1.revoke!(kind: "revoked", reason: "leaks data", by: @user)
    Audit.stubs(:create!).raises(ActiveRecord::StatementInvalid, "connection lost")

    assert_enqueued_with(job: Packages::RevocationSweepJob, args: [ [ @v1.id ] ]) do
      Packages::RevocationSweepJob.perform_now([ @v1.id ])
    end
  end

  test "a second sweep changes nothing and writes no second audit" do
    @v1.revoke!(kind: "revoked", reason: "leaks data", by: @user)
    Packages::RevocationSweepJob.perform_now([ @v1.id ])
    stamped = rows(@installs.first).map(&:package_revoked_at)

    assert_no_difference -> { Audit.where(action: "package.revoked").count } do
      Packages::RevocationSweepJob.perform_now([ @v1.id ])
    end
    assert_equal stamped, rows(@installs.first).map { |row| row.reload.package_revoked_at }
  end

  test "a withdrawn version, an uninstalled install and an unknown id are left alone" do
    @v1.revoke!(kind: "withdrawn", reason: "moved", by: @user)
    Packages::RevocationSweepJob.perform_now([ @v1.id, -1 ])
    assert rows(@installs.first).all?(&:enabled?)

    @installs.first.update!(uninstalled_at: Time.current)
    @v1.revoke!(kind: "revoked", reason: "leaks data", by: @user)
    Packages::RevocationSweepJob.perform_now([ @v1.id ])

    assert rows(@installs.first).all?(&:enabled?)
    assert rows(@installs.second).none?(&:enabled?)
  end

  test "a private version is swept only in its own company's projects" do
    @company.update!(slug: "acme")
    private_v1 = record_version(px(5), company: @company, publisher: @user)
    install = install_px(private_v1, project: create(:project, company: @company, owner: @user), session: @session)
    outsider = create(:user, :employee, :onboarding_completed)
    stray = create(:project, company: outsider.companies.first, owner: outsider)
    install.update_columns(project_id: stray.id)
    private_v1.revoke!(kind: "revoked", reason: "leaks data", by: @user)

    Packages::RevocationSweepJob.perform_now([ private_v1.id ])

    assert rows(install).all?(&:enabled?)
    assert_not Audit.exists?(auditable: install, action: "package.revoked")
  end
end
