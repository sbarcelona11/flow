# frozen_string_literal: true

require "test_helper"

# The company's private catalog (P6 Task 6, C9, C14, C15): publish from a project, list, install, withdraw and revoke, and
# the tenant isolation of every one of those.
class Web::Company::CompanyPackagesTest < ActionDispatch::IntegrationTest
  include CompositeHelper

  setup do
    build_composite_project
    resolve_hosts_publicly!
    @block = create(:module_definition, scope: @project, kind: "block", namespace: "local", slug: "get-invoice", version: 1,
                                        bound_connection: @connector, manifest: {
                                          "kind" => "block", "namespace" => "local", "slug" => "get-invoice", "version" => 1,
                                          "label" => "Get invoice", "executor" => "action", "effect" => "read",
                                          "ports" => { "in" => {}, "out" => { "invoice" => "aixle/string@1" } },
                                          "uses" => { "transport" => "rest", "connection" => "billing", "operation" => "get_invoice" }
                                        })
    @member = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @viewer = create(:user, :viewer, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(@member)
    @project.add_collaborator(@viewer)
  end

  def publish_path = company_project_package_publications_path(@project)

  def publish_params(**extra)
    { slug: "billing", name: "Billing", summary: "Invoices", version: 1, api_connector_ids: [ @connector.id ],
      module_definition_ids: [ @block.id ] }.merge(extra)
  end

  def publish(**extra)
    post publish_path, params: publish_params(**extra), as: :json
  end

  def published(by: @user, version: 1)
    sign_in_as(by)
    publish(version: version)
    assert_response :created
    PackageVersion.for_company(@company).find_by!(version: version)
  end

  # A second company with its own member, signed in on a fresh session.
  def other_company_user
    company = create(:company)
    enable_company_feature(:workflow_action_steps, company)
    create(:user, :employee, :onboarding_completed, company: company, password: AuthHelper::TEST_PASSWORD)
  end

  def approval_with_reviewers
    create(:step, workflow: @workflow, name: "Sign off", position: 1, kind: "approval", agent: nil,
                  kind_config: { "reviewers" => [ { "type" => "user", "id" => @user.id } ] })
  end

  test "the dialog's list names the approvals that have reviewers" do
    approval = approval_with_reviewers
    create(:step, workflow: @workflow, name: "Plain approval", position: 2, kind: "approval", agent: nil, kind_config: {})
    create(:step, workflow: @workflow, name: "Gone", position: 3, kind: "approval", agent: nil, deleted_at: Time.current,
                  kind_config: { "reviewers" => [ { "type" => "user", "id" => @user.id } ] })
    foreign = create(:workflow, scope: create(:project, company: @company, owner: @user), name: "Elsewhere")
    create(:step, workflow: foreign, name: "Foreign sign off", position: 1, kind: "approval", agent: nil,
                  kind_config: { "reviewers" => [ { "type" => "user", "id" => @user.id } ] })
    sign_in_as(@user)

    get new_company_project_package_publication_path(@project), as: :json

    assert_equal [ { "workflow_id" => @workflow.id, "step_id" => approval.id, "step_name" => "Sign off" } ], response.parsed_body["reviewer_steps"]
    assert_not_includes response.body, %("id":#{@user.id})
  end

  test "reviewer labels sent as the dialog sends them are kept" do
    approval = approval_with_reviewers
    sign_in_as(@user)

    post publish_path, params: { slug: "signoff", name: "Sign off", version: 1, workflowIds: [ @workflow.id ],
                                 reviewerLabels: { approval.id.to_s => "Account manager" } }, as: :json

    assert_response :created
    package = PackageVersion.for_company(@company).find_by!(slug: "signoff")
    assert_equal "Account manager", package.definition["workflows"].sole["steps"].sole.dig("kind_config", "reviewer_placeholder", "label")
  end

  test "the dialog's list offers only reviewed, enabled connectors and blocks made in the project" do
    waiting = create(:api_connector, :proposed, scope: @project, name: "waiting")
    pending_block = create(:module_definition, scope: @project, kind: "block", namespace: "local", slug: "later", version: 1,
                                               bound_connection: @connector, manifest: @block.manifest.merge("slug" => "later"))
    pending_block.update_columns(reviewed_at: nil, enabled: false)
    sign_in_as(@user)

    get new_company_project_package_publication_path(@project), as: :json

    assert_response :success
    body = response.parsed_body
    assert_equal [ @company.slug ], [ body["namespace"] ]
    assert_equal [ @connector.id ], body["connectors"].pluck("id")
    assert_equal [ "billing" ], body["connectors"].pluck("name")
    assert_equal [ @block.id ], body["blocks"].pluck("id")
    assert_equal [ "Invoices" ], body["workflows"].pluck("name")
    assert_not_includes body["connectors"].pluck("id"), waiting.id
    assert_not_includes body["blocks"].pluck("id"), pending_block.id
  end

  test "a writer publishes version 1, and publishing it again is refused with the version unchanged" do
    sign_in_as(@member)

    publish
    assert_response :created
    row = PackageVersion.for_company(@company).sole
    assert_equal [ "#{@company.slug}/billing@1", @member.id ], [ response.parsed_body["ref"], row.published_by_id ]
    assert_equal company_company_package_path("billing"), response.parsed_body["path"]
    digest = row.package_digest

    publish
    assert_response :unprocessable_content
    assert_match(/already published/, response.parsed_body["error"])
    assert_equal [ digest ], PackageVersion.for_company(@company).pluck(:package_digest)
  end

  test "a viewer can't publish" do
    sign_in_as(@viewer)

    publish

    assert_not_equal 201, response.status
    assert_empty PackageVersion.all
  end

  test "the export's refusal reasons come back for the dialog" do
    @connector.update_columns(reviewed_at: nil, enabled: false)
    sign_in_as(@user)

    publish

    assert_response :unprocessable_content
    assert_match(/waiting for review/, response.parsed_body["errors"].join)
  end

  test "a company without the feature gets nothing from the publish endpoints" do
    FeatureFlag.find_by!(key: "workflow_action_steps").overrides.destroy_all
    Current.feature_snapshot = nil
    sign_in_as(@user)

    get new_company_project_package_publication_path(@project), as: :json
    assert_response :not_found
    publish
    assert_response :not_found
  end

  test "a member of the company sees the package page and the Your company list; the listing carries the named publisher" do
    row = published(by: @member)
    sign_in_as(@viewer)

    get templates_path(tab: "company")

    assert_response :success
    assert_inertia_props do |props|
      listed = JSON.parse(props.to_json, symbolize_names: true)[:companyPackages]
      listed.size == 1 && listed.first.values_at(:trust, :source, :publishedBy, :identifier) == [ "company", "company", @member.name, row.identifier ]
    end

    get company_company_package_path("billing")
    assert_response :success
    assert_inertia_page "Company/Packages/ShowPage"
  end

  test "another company gets a 404 on the package page, the install page and the install, and its listings never show it" do
    row = published
    outsider = other_company_user
    sign_in_as(outsider)

    get company_company_package_path("billing")
    assert_response :not_found
    get new_company_template_install_path(namespace: @company.slug, slug: "billing", version: 1, source: "company")
    assert_response :not_found
    post company_template_installs_path, params: { namespace: @company.slug, slug: "billing", version: 1, source: "company",
                                                    idempotency_key: "x", digest: "d", project_name: "Stolen" }
    assert_response :not_found
    post withdraw_version_company_company_package_path("billing", 1)
    assert_response :not_found
    post revoke_version_company_company_package_path("billing", 1), params: { reason: "x" }
    assert_response :not_found
    get templates_path(tab: "company")
    assert_inertia_props { |props| JSON.parse(props.to_json)["companyPackages"] == [] }
    assert_nil row.reload.revoked_at
    assert_equal 0, TemplateInstall.count
  end

  test "the same slug may be published by two companies and each only sees its own" do
    row = published
    other = other_company_user
    other_project = create(:project, company: other.companies.first, owner: other)
    other_connector = create(:api_connector, scope: other_project, name: "mine")
    sign_in_as(other)

    post company_project_package_publications_path(other_project), params: { slug: "billing", name: "Theirs", version: 1, api_connector_ids: [ other_connector.id ] }, as: :json

    assert_response :created
    assert_equal 2, PackageVersion.where(slug: "billing").count
    get company_company_package_path("billing")
    assert_inertia_props { |props| JSON.parse(props.to_json)["package"]["name"] == "Theirs" }
    assert_not_equal row.company_id, PackageVersion.for_company(other.companies.first).sole.company_id
  end

  test "a published package installs into a project of the same company, as 'Your company'" do
    row = published
    target = create(:project, company: @company, owner: @user)
    sign_in_as(@user)

    get new_company_template_install_path(namespace: @company.slug, slug: "billing", version: 1, source: "company", project_id: target.id)

    assert_response :success
    assert_inertia_props do |props|
      plain = JSON.parse(props.to_json, symbolize_names: true)
      plain[:plan][:permissions][:trust] == "company" && plain[:template][:trust] == "company" &&
        plain[:plan][:permissions][:packages].first[:publisher] == @user.name
    end

    plan = Templates::Installer.new(package_version: row, user: @user, target: { project: target }, idempotency_key: "x").plan(require_inputs: false)
    post company_template_installs_path, params: { namespace: @company.slug, slug: "billing", version: 1, source: "company",
                                                    project_id: target.id, idempotency_key: "k1", digest: plan.digest }

    install = target.template_installs.sole
    assert_redirected_to company_project_template_install_path(target, install)
    assert_equal row, install.package_version
    assert_equal [ false ], ApiConnector.for_project(target).where.not(template_install_id: nil).pluck(:enabled)
  end

  test "a withdrawn version leaves Your company and can't be installed; what was installed is untouched" do
    row = published
    sign_in_as(@user)

    post withdraw_version_company_company_package_path("billing", 1), params: { reason: "Superseded" }

    assert_redirected_to company_company_package_path("billing")
    row.reload
    assert_equal %w[withdrawn Superseded], [ row.revocation_kind, row.revocation_reason ]
    get templates_path(tab: "company")
    assert_inertia_props { |props| JSON.parse(props.to_json)["companyPackages"] == [] }
    get new_company_template_install_path(namespace: @company.slug, slug: "billing", version: 1, source: "company", project_id: @project.id)
    assert_response :success
    assert_inertia_props { |props| JSON.parse(props.to_json)["error"].to_s.include?("withdrawn") }
    assert_equal "package.revoked", Audit.where(auditable: row).last.action
    assert_no_enqueued_jobs only: Packages::RevocationSweepJob
  end

  test "an admin or the publisher revokes; anyone else in the company is refused" do
    row = published(by: @member)
    sign_in_as(@viewer)
    post revoke_version_company_company_package_path("billing", 1), params: { reason: "bad" }
    assert_nil row.reload.revoked_at

    other_member = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(other_member)
    post revoke_version_company_company_package_path("billing", 1), params: { reason: "bad" }
    assert_nil row.reload.revoked_at

    sign_in_as(@member)
    assert_enqueued_with(job: Packages::RevocationSweepJob, args: [ [ row.id ] ]) do
      post revoke_version_company_company_package_path("billing", 1), params: { reason: "Leaks a token" }
    end
    assert_equal %w[revoked], [ row.reload.revocation_kind ]
    audit = Audit.where(action: "package.revoked", auditable: row).sole
    assert_equal [ "revoked", "Leaks a token" ], audit.audited_changes.values_at("kind", "reason")

    other_row = published(by: @member, version: 2)
    sign_in_as(@user)
    post revoke_version_company_company_package_path("billing", 2), params: { reason: "Admin call" }
    assert_equal "revoked", other_row.reload.revocation_kind
  end

  test "a revoke needs a reason, and a revoked version can't be installed" do
    row = published
    sign_in_as(@user)

    post revoke_version_company_company_package_path("billing", 1), params: { reason: " " }
    assert_nil row.reload.revoked_at

    post revoke_version_company_company_package_path("billing", 1), params: { reason: "Bad" }
    get new_company_template_install_path(namespace: @company.slug, slug: "billing", version: 1, source: "company", project_id: @project.id)
    assert_inertia_props { |props| JSON.parse(props.to_json)["error"].to_s.include?("withdrawn: Bad") }
  end

  test "an impersonated session can't withdraw or revoke a version" do
    row = published
    sign_in_as(@user)
    UserSession.where(user: @user).update_all(impersonator_id: create(:user, :super_admin).id)

    post withdraw_version_company_company_package_path("billing", 1), params: { reason: "Superseded" }
    post revoke_version_company_company_package_path("billing", 1), params: { reason: "Bad" }

    assert_nil row.reload.revoked_at
    assert_no_enqueued_jobs only: Packages::RevocationSweepJob
  end
end
