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

  test "create as JSON into the project the package was publish_billing from is refused and installs nothing" do
    publish_billing
    body = plan_json(project: @project)
    create_install(project_id: @project.id, digest: body.dig("plan", "digest").to_s, idempotency_key: "k2")
    assert_includes [ 409, 422 ], response.status
    assert response.parsed_body["error"].present?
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
