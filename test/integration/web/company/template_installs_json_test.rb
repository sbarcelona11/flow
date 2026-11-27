# frozen_string_literal: true

require "test_helper"

# The JSON side of the install flow, used by the builder's "Install and add" dialog (P11 Task 5): the same plan and the same
# install as the page, answered as JSON.
class Web::Company::TemplateInstallsJsonTest < ActionDispatch::IntegrationTest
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
    @target = create(:project, company: @company, owner: @user)
  end

  test "new answers the install plan as JSON" do
    publish_billing
    body = plan_json
    assert_response :success
    assert body["plan"]["digest"].present?
    assert body["idempotencyKey"].present?
    assert_equal 0, TemplateInstall.count
  end

  test "create as JSON installs, enables and answers the install and its pending setup" do
    publish_billing
    body = plan_json
    create_install(digest: body["plan"]["digest"], idempotency_key: body["idempotencyKey"])
    assert_response :created
    install = TemplateInstall.sole
    assert_equal [ install.id, company_project_template_install_path(@target, install) ], response.parsed_body.values_at("installId", "setupPath")
    assert_kind_of Integer, response.parsed_body["pendingItems"]
    assert ModuleDefinition.for_project(@target).find_by!(slug: "get-invoice").enabled?
  end

  test "create as JSON counts an OAuth 2.0 connector nobody connected as pending and links to it" do
    create(:config_item, name: "BILLING_CLIENT_ID", value: "cid", scope: @project)
    create(:config_item, :secret, name: "BILLING_CLIENT_SECRET", value: "secret", scope: @project)
    @connector.update!(auth_type: "oauth2", auth_config: { "flow" => "authorization_code", "token_url" => "https://auth.example.com/token",
                                                           "authorization_url" => "https://auth.example.com/authorize",
                                                           "client_id_item" => "BILLING_CLIENT_ID", "client_secret_item" => "BILLING_CLIENT_SECRET" })
    publish_billing
    body = plan_json
    create_install(digest: body["plan"]["digest"], idempotency_key: body["idempotencyKey"])
    assert_response :created

    connector = ApiConnector.for_project(@target).sole
    assert_equal [ { "name" => connector.name, "path" => edit_company_project_api_connector_path(@target, connector) } ], response.parsed_body["connect"]
    assert_operator response.parsed_body["pendingItems"], :>=, 1
  end

  test "create as JSON without a confirmed digest installs nothing" do
    publish_billing
    body = plan_json
    create_install(idempotency_key: body["idempotencyKey"])
    assert_response :conflict
    assert response.parsed_body["error"].present?
    assert_equal 0, TemplateInstall.count
  end

  test "create as JSON with a stale digest installs nothing" do
    publish_billing
    create_install(digest: "stale", idempotency_key: "k1")
    assert_response :conflict
    assert response.parsed_body["plan"].present?
    assert_equal 0, TemplateInstall.count
  end

  test "the JSON plan for the project the package was published from carries the reason and no plan" do
    publish_billing
    body = plan_json(project: @project)
    assert_response :success
    assert_nil body["plan"]
    assert_equal Modules::CompanyLibrary::PUBLISHED_HERE, body["error"]
  end

  test "create as JSON into the project the package was published from answers 422 with a valid digest and installs nothing" do
    publish_billing
    row = PackageVersion.for_company(@company).sole
    digest = Templates::Installer.new(package_version: row, user: @user, target: { project: @project },
                                      idempotency_key: "probe").plan(require_inputs: false).digest
    create_install(project_id: @project.id, digest: digest, idempotency_key: "k2")
    assert_response :unprocessable_content
    assert_equal Modules::CompanyLibrary::PUBLISHED_HERE, response.parsed_body["error"]
    assert_equal 0, TemplateInstall.count
  end

  test "create as JSON into the source project without a digest also answers the refusal, not a plan" do
    publish_billing
    create_install(project_id: @project.id, idempotency_key: "k3")
    assert_response :unprocessable_content
    assert_nil response.parsed_body["plan"]
    assert_equal 0, TemplateInstall.count
  end

  test "a revoked, withdrawn or held version cannot be planned or created as JSON" do
    publish_billing
    row = PackageVersion.for_company(@company).sole
    digest = plan_json.dig("plan", "digest")
    { "revoked" => { revoked_at: Time.current, revocation_kind: "revoked", revocation_reason: "bad" },
      "withdrawn" => { revoked_at: Time.current, revocation_kind: "withdrawn", revocation_reason: "old" },
      "held" => { revoked_at: nil, revocation_kind: nil, revocation_reason: nil, review_state: "held" } }.each do |name, attributes|
      row.update_columns(revoked_at: nil, revocation_kind: nil, revocation_reason: nil, review_state: "approved")
      row.update_columns(attributes)

      body = plan_json
      assert body["error"].present? || body.dig("plan", "errors").present?, "#{name}: no plan problem"

      create_install(digest: digest, idempotency_key: "k-#{name}")
      assert_includes [ 409, 422 ], response.status, name
      assert_equal 0, TemplateInstall.count, name
    end
  end

  test "a member of the company without write access to the target project is refused as JSON" do
    publish_billing
    stranger = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(stranger)
    get new_company_template_install_path(namespace: @company.slug, slug: "billing", version: 1, source: "company",
                                          project_id: @target.id), as: :json
    assert_response :not_found
    create_install(digest: "anything", idempotency_key: "k4")
    assert_response :not_found
    assert_equal 0, TemplateInstall.count
  end

  test "create as JSON from an impersonated session answers a JSON refusal and installs nothing" do
    publish_billing
    body = plan_json
    Authoring::Review.stubs(:web_reviewer).raises(Authoring::Review::ImpersonationRefused)
    create_install(digest: body.dig("plan", "digest"), idempotency_key: body["idempotencyKey"])
    assert_response :forbidden
    assert_match(/own session/, response.parsed_body["error"])
    assert_equal 0, TemplateInstall.count
  end

  test "another company's package is not found as JSON" do
    publish_billing
    other = create(:company)
    enable_company_feature(:workflow_action_steps, other)
    outsider = create(:user, :employee, :onboarding_completed, company: other, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(outsider)
    get new_company_template_install_path(company_slug: other.slug, namespace: @company.slug, slug: "billing", version: 1,
                                          source: "company"), as: :json
    assert_response :not_found
    assert_equal 0, TemplateInstall.count
  end

  private

  def publish_billing
    sign_in_as(@user)
    post company_project_package_publications_path(@project), params: { slug: "billing", name: "Billing", summary: "Invoices",
                                                                        version: 1, api_connector_ids: [ @connector.id ],
                                                                        module_definition_ids: [ @block.id ] }, as: :json
    assert_response :created
  end

  def plan_json(project: @target)
    get new_company_template_install_path(namespace: @company.slug, slug: "billing", version: 1, source: "company",
                                          project_id: project.id), as: :json
    response.parsed_body
  end

  def create_install(**extra)
    post company_template_installs_path,
         params: { namespace: @company.slug, slug: "billing", version: 1, source: "company", project_id: @target.id,
                   enable_now: true }.merge(extra), as: :json
  end
end
