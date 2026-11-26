# frozen_string_literal: true

require "test_helper"

# The install page for a package that brings REST connectors and blocks: what it shows, and "Install and enable" versus
# "Install for review" (P6 Task 5, C10, C11).
class Web::Company::TemplateInstallPackagesTest < ActionDispatch::IntegrationTest
  include CompositeHelper

  TEMPLATES = Rails.root.join("test/fixtures/files/templates")

  setup do
    @company = create(:company)
    @user = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
    package = Templates::Package.from_directory(TEMPLATES.join("acme-api"))
    @version = record_version(package)
    @template = CatalogTemplate.new.assign_package(package, commit_sha: @version.commit_sha).tap(&:save!)
  end

  def plan_digest(bindings: {})
    Templates::Installer.new(catalog_template: @template, user: @user, target: { project: @project }, idempotency_key: "x",
                             secret_bindings: bindings).plan(require_inputs: false).digest
  end

  def install(enable_now: false, digest: plan_digest, key: "page-1", **extra)
    post company_template_installs_path, params: {
      namespace: "acme", slug: "acme-api", version: 1, project_id: @project.id, idempotency_key: key, digest: digest,
      enable_now: enable_now ? "1" : nil
    }.compact.merge(extra)
  end

  def plain(props) = JSON.parse(props.to_json, symbolize_names: true)

  def package_rows
    connectors = ApiConnector.for_project(@project).to_a
    connectors + ApiOperation.where(api_connector: connectors).to_a + ModuleDefinition.for_project(@project).to_a
  end

  test "the install page shows every host, which secret goes where, the operations, the modules and the trust" do
    secret = @project.config_items.create!(name: "BILLING_KEY", item_type: "secret", value: "s3cr3t-value")
    sign_in_as(@user)

    get new_company_template_install_path(namespace: "acme", slug: "acme-api", version: 1, project_id: @project.id,
                                          secret_bindings: { "ACME_TOKEN" => { "config_item_id" => secret.id } })

    assert_response :success
    assert_not_includes response.body, "s3cr3t-value"
    assert_inertia_props do |shipped|
      props = plain(shipped)
      permissions = props[:plan][:permissions]
      permissions[:hosts] == [ { host: "api.example.com", connector: "Acme", authType: "bearer", authHost: false, resultHost: false,
                                 newToProject: true },
                               { host: "files.acme-cdn.com", connector: "Acme", authHost: false, resultHost: true, newToProject: true } ] &&
        permissions[:secrets] == [ { name: "ACME_TOKEN", host: "api.example.com", connector: "Acme",
                                     binding: { kind: "config_item", installName: "BILLING_KEY", configItemId: secret.id } } ] &&
        permissions[:operations].pluck(:label, :effect, :costCents) == [ [ "POST /v1/clients/{client_id}/invoices", "write", 2 ],
                                                                          [ "POST /v1/renders", "write", nil ], [ "GET /v1/clients", "read", nil ] ] &&
        permissions[:modules].pluck(:ref) == %w[acme/client@1 acme/list-clients@1] &&
        permissions[:trust] == "community" && props[:plan][:dependencies] == [] &&
        props[:configItems] == [ { id: secret.id, name: "BILLING_KEY" } ] &&
        props[:selection][:secretBindings] == [ { key: "ACME_TOKEN", value: "item:#{secret.id}" } ]
    end
  end

  test "Install and enable approves every created row as the person, in the same request" do
    sign_in_as(@user)
    digest = plan_digest(bindings: { "ACME_TOKEN" => { "value" => "typed" } })

    install(enable_now: true, digest: digest, secret_bindings: { "ACME_TOKEN" => { "value" => "tok-123" } })

    install_row = @project.template_installs.sole
    assert_redirected_to company_project_template_install_path(@project, install_row)
    rows = package_rows
    assert_equal 6, rows.size
    assert_equal [ [ true, @user.id ] ], rows.map { |row| [ row.enabled, row.reviewed_by_id ] }.uniq
    assert_equal 6, Audit.where(action: "authoring.approved", user: @user).count
    assert_equal "tok-123", @project.config_items.find_by!(name: "ACME_TOKEN").decrypted_value
    assert_equal({ "config_item_name" => "ACME_TOKEN" }, ApiConnector.for_project(@project).sole.auth_config)
  end

  test "Install for review leaves every row waiting and the checklist says what waits" do
    sign_in_as(@user)

    install

    install_row = @project.template_installs.sole
    assert_redirected_to company_project_template_install_path(@project, install_row)
    assert_equal [ [ false, nil ] ], package_rows.map { |row| [ row.enabled, row.reviewed_at ] }.uniq
    assert_equal 0, Audit.where(action: "authoring.approved").count

    get company_project_template_install_path(@project, install_row)
    assert_inertia_props do |shipped|
      props = plain(shipped)
      props[:waitingForReview] == { connectors: 1, operations: 3, modules: 2 } && props[:reviewPaths][:connectors].present?
    end
  end

  def review_rows(install_row)
    get company_project_template_install_path(@project, install_row)
    plain(inertia.props)[:review]
  end

  def approve_all(install_row, rows)
    post approve_company_project_template_install_path(@project, install_row),
         params: { digests: rows.map { |row| row.slice(:type, :id, :digest) } }
  end

  test "the install's checklist approves every row it waits for in one post, with what was shown" do
    sign_in_as(@user)
    install
    install_row = @project.template_installs.sole

    rows = review_rows(install_row)
    assert_equal %w[ApiConnector ApiOperation ApiOperation ApiOperation ModuleDefinition ModuleDefinition], rows.pluck(:type)
    assert_equal [ "ACME_TOKEN → api.example.com" ], rows.first[:secretBindings]
    approve_all(install_row, rows)

    assert_redirected_to company_project_template_install_path(@project, install_row)
    assert_equal [ [ true, @user.id ] ], package_rows.map { |row| [ row.enabled, row.reviewed_by_id ] }.uniq
    assert_equal 6, Audit.where(action: "authoring.approved").count
  end

  test "approving an install's rows refuses a digest of something else and approves nothing" do
    sign_in_as(@user)
    install
    install_row = @project.template_installs.sole
    rows = review_rows(install_row)
    ApiOperation.find(rows.second[:id]).update_columns(path: "/elsewhere")

    approve_all(install_row, rows)

    assert_response :conflict
    assert_equal [ nil ], package_rows.map(&:reviewed_at).uniq
  end

  test "an install's approval only reaches its own rows" do
    sign_in_as(@user)
    install
    install_row = @project.template_installs.sole
    foreign = create(:api_connector, :proposed, scope: @project, name: "Other")

    approve_all(install_row, [ { type: "ApiConnector", id: foreign.id, digest: Authoring::Review.digest_for(foreign) } ])

    assert_response :not_found
    assert_nil foreign.reload.reviewed_at
  end

  test "an impersonated session can't approve an install's rows" do
    sign_in_as(@user)
    install
    install_row = @project.template_installs.sole
    rows = review_rows(install_row)
    UserSession.where(user: @user).update_all(impersonator_id: create(:user, :super_admin).id)

    approve_all(install_row, rows)

    assert_response :redirect
    assert_equal [ nil ], package_rows.map(&:reviewed_at).uniq
  end

  test "the review drawers say which package a row came from and who stands behind it" do
    sign_in_as(@user)
    install
    connector = ApiConnector.for_project(@project).sole
    block = ModuleDefinition.for_project(@project).find_by!(kind: "block")

    get review_company_project_api_connector_path(@project, connector), as: :json
    assert_equal({ "ref" => "acme/acme-api@1", "trust" => "community" }, response.parsed_body["packageSource"])

    get company_project_module_definition_path(@project, block), as: :json
    assert_equal({ "ref" => "acme/acme-api@1", "trust" => "community" }, response.parsed_body["packageSource"])
  end

  test "Install and enable without the confirmed plan digest installs nothing" do
    sign_in_as(@user)

    assert_no_difference -> { TemplateInstall.count } do
      install(enable_now: true, digest: "")
    end

    assert_response :conflict
    assert_inertia_component "Templates/InstallPage"
    assert_empty package_rows
  end

  test "a stale digest answers 409 with the current plan and changes nothing" do
    sign_in_as(@user)

    assert_no_difference -> { TemplateInstall.count } do
      install(enable_now: true, digest: "stale")
    end

    assert_response :conflict
    assert_inertia_component "Templates/InstallPage"
    assert_inertia_props { |props| props[:plan][:digest] == plan_digest && props[:error].include?("review it again") }
    assert_empty package_rows
  end

  test "a secret typed as a value but posted blank no longer matches the plan the person confirmed" do
    sign_in_as(@user)
    digest = plan_digest(bindings: { "ACME_TOKEN" => { "value" => "typed" } })

    install(enable_now: true, digest: digest, secret_bindings: { "ACME_TOKEN" => { "value" => "" } })

    assert_response :conflict
    assert_empty package_rows
  end

  test "an existing same-named secret is never adopted: the connector names a fresh item unless the person binds it" do
    @project.config_items.create!(name: "ACME_TOKEN", item_type: "secret", value: "old")
    sign_in_as(@user)

    install(enable_now: true)

    assert_equal({ "config_item_name" => "ACME_TOKEN_2" }, ApiConnector.for_project(@project).sole.auth_config)
    assert @project.template_installs.sole.setup_items.exists?(kind: "secret")
  end

  test "a person binds an existing secret on the page, and one from another project is refused" do
    item = @project.config_items.create!(name: "BILLING_KEY", item_type: "secret", value: "s")
    sign_in_as(@user)
    bindings = { "ACME_TOKEN" => { "config_item_id" => item.id.to_s } }

    install(enable_now: true, digest: plan_digest(bindings: bindings), secret_bindings: bindings)

    assert_equal({ "config_item_name" => "BILLING_KEY" }, ApiConnector.for_project(@project).sole.auth_config)

    other = create(:project, company: @company, owner: @user).config_items.create!(name: "FOREIGN", item_type: "secret", value: "x")
    other_project = create(:project, company: @company, owner: @user)
    assert_no_difference -> { TemplateInstall.count } do
      post company_template_installs_path, params: {
        namespace: "acme", slug: "acme-api", version: 1, project_id: other_project.id, idempotency_key: "page-2",
        digest: "anything", enable_now: "1", secret_bindings: { "ACME_TOKEN" => { "config_item_id" => other.id.to_s } }
      }
    end
    assert_match(/Config Item of this project/, flash[:alert])
  end

  test "an impersonated session can't install, let alone enable" do
    sign_in_as(@user)
    UserSession.where(user: @user).update_all(impersonator_id: create(:user, :super_admin).id)

    assert_no_difference -> { TemplateInstall.count } do
      install(enable_now: true)
    end

    assert_response :redirect
    assert_match(/own session/, flash[:alert])
  end

  test "a signed-out session can't enable: it is sent to sign in and nothing is installed" do
    sign_in_as(@user)
    digest = plan_digest
    UserSession.where(user: @user).find_each(&:revoke!)

    assert_no_difference -> { TemplateInstall.count } do
      install(enable_now: true, digest: digest)
    end

    assert_redirected_to login_path
  end

  test "a revoked package version is refused and nothing is installed" do
    sign_in_as(@user)
    digest = plan_digest
    @version.revoke!(kind: "revoked", reason: "leaked token", by: nil)

    assert_no_difference -> { TemplateInstall.count } do
      install(enable_now: true, digest: digest)
    end

    assert_response :redirect
    assert_match(/revoked|can't be installed/, flash[:alert])
  end

  test "an approval that fails rolls the whole install back" do
    sign_in_as(@user)

    Authoring::Review.stub(:approve!, ->(*, **) { raise Authoring::Review::ContentChanged, "ApiConnector 1 changed" }) do
      assert_no_difference -> { TemplateInstall.count } do
        install(enable_now: true)
      end
    end

    assert_response :redirect
    assert_match(/nothing was installed/, flash[:alert])
    assert_empty package_rows
  end
end
