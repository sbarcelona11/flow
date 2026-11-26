# frozen_string_literal: true

require "test_helper"

class Web::Company::TemplateInstallsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    create(:tool, :system, name: "board_add_comment")
    stub_mcp_servers_answering!
    @template = create_catalog_template
  end

  test "a guest who presses Install signs in and lands back on the version they saw" do
    get install_template_path("acme", "dev-team-sdlc", version: 3)
    assert_redirected_to login_path

    post login_path, params: { email: @user.email, password: AuthHelper::TEST_PASSWORD }

    assert_redirected_to new_company_template_install_path(company_slug: @company.slug, namespace: "acme",
                                                           slug: "dev-team-sdlc", version: 3)
  end

  test "a guest who opens a company's install page signs in and lands back on it" do
    get new_company_template_install_path(company_slug: @company.slug, namespace: "acme", slug: "dev-team-sdlc", version: 3)
    assert_redirected_to login_path

    post login_path, params: { email: @user.email, password: AuthHelper::TEST_PASSWORD }

    assert_redirected_to new_company_template_install_path(company_slug: @company.slug, namespace: "acme",
                                                           slug: "dev-team-sdlc", version: 3)
  end

  test "a signed-in visitor of the catalog installs into the company they were last on" do
    sign_in_as(@user)

    get install_template_path("acme", "dev-team-sdlc", version: 3)

    assert_redirected_to new_company_template_install_path(company_slug: @company.slug, namespace: "acme",
                                                           slug: "dev-team-sdlc", version: 3)
  end

  test "the install page renders the plan for a new project" do
    sign_in_as(@user)

    get new_company_template_install_path(namespace: "acme", slug: "dev-team-sdlc", version: 3)

    assert_response :success
    assert_inertia_page "Templates/InstallPage"
    assert_inertia_props do |props|
      props[:plan][:target] == "new_project" && props[:plan][:resolved] && props[:idempotencyKey].present? &&
        props[:projects].empty?
    end
  end

  test "Install and enable creates the project, approves its servers as the person, and goes to its setup checklist" do
    sign_in_as(@user)
    plan = Templates::Installer.new(catalog_template: @template, user: @user, target: { company: @company },
                                    idempotency_key: "x").plan

    assert_difference -> { @company.projects.count }, 1 do
      post company_template_installs_path, params: {
        namespace: "acme", slug: "dev-team-sdlc", version: 3, idempotency_key: "page-1", digest: plan.digest,
        inputs: { review_language: "German" }, secrets: { SENTRY_TOKEN: "tok-1" }, enable_now: true
      }
    end

    project = @company.projects.order(:id).last
    assert_redirected_to company_project_template_install_path(project, project.template_installs.sole)
    assert_equal "tok-1", project.config_items.find_by!(name: "SENTRY_TOKEN").decrypted_value
    project.mcp_servers.each do |server|
      assert_equal [ "web", @user.id, true ], [ server.origin, server.reviewed_by_id, server.enabled ]
    end
    assert_equal 2, project.mcp_servers.count
  end

  test "Install for review leaves every MCP server the template brings waiting for review" do
    sign_in_as(@user)
    plan = Templates::Installer.new(catalog_template: @template, user: @user, target: { company: @company },
                                    idempotency_key: "x").plan

    post company_template_installs_path, params: {
      namespace: "acme", slug: "dev-team-sdlc", version: 3, idempotency_key: "page-2", digest: plan.digest,
      inputs: { review_language: "German" }
    }

    project = @company.projects.order(:id).last
    assert_equal 2, project.mcp_servers.count
    project.mcp_servers.each do |server|
      assert_equal [ "package", false, nil ], [ server.origin, server.enabled, server.reviewed_at ]
    end
    assert_not_requested :any, /.*/
  end

  test "Install and enable without the confirmed digest installs nothing" do
    sign_in_as(@user)

    assert_no_difference -> { Project.count } do
      post company_template_installs_path, params: { namespace: "acme", slug: "dev-team-sdlc", version: 3, idempotency_key: "p",
                                                     inputs: { review_language: "German" }, enable_now: true }
    end
    assert_response :conflict
  end

  test "the install page shows where each MCP server points and which Config Item goes there" do
    sign_in_as(@user)

    get new_company_template_install_path(namespace: "acme", slug: "dev-team-sdlc", version: 3)

    assert_inertia_props do |props|
      sentry = props[:plan][:servers].find { |server| server["name"] == "Sentry" }
      sentry == { "key" => "sentry", "name" => "Sentry", "transport" => "http", "destination" => "https://mcp.sentry.dev",
                  "configItems" => [ { "name" => "SENTRY_ORG", "goesTo" => "https://mcp.sentry.dev" } ] }
    end
  end

  test "a required setting with no default still gets the plan, and installing without it sends the user back" do
    definition = @template.definition.deep_dup
    definition["inputs"] << { "key" => "staging_url", "label" => "Staging URL", "type" => "string", "required" => true }
    @template.update!(definition: definition)
    sign_in_as(@user)

    get new_company_template_install_path(namespace: "acme", slug: "dev-team-sdlc", version: 3)

    assert_response :success
    assert_inertia_props { |props| props[:plan].present? && props[:error].nil? }

    digest = Templates::Installer.new(catalog_template: @template, user: @user, target: { company: @company },
                                      idempotency_key: "x").plan(require_inputs: false).digest
    assert_no_difference -> { Project.count } do
      post company_template_installs_path, params: {
        namespace: "acme", slug: "dev-team-sdlc", version: 3, idempotency_key: "p", digest: digest,
        inputs: { review_language: "German" }
      }
    end

    assert_redirected_to new_company_template_install_path(namespace: "acme", slug: "dev-team-sdlc",
                                                           inputs: { review_language: "German" })
    assert_equal "Staging URL is required", flash[:alert]
  end

  test "a template with an action step sends the user back with the reason while action steps are off" do
    definition = @template.definition.deep_dup
    definition["workflows"].first["steps"] << { "key" => "lines", "name" => "Lines", "kind" => "action",
                                                "kind_config" => { "target" => "wrapper", "tool" => "run_tests", "effect" => "write" } }
    @template.update!(definition: definition)
    sign_in_as(@user)
    digest = Templates::Installer.new(catalog_template: @template, user: @user, target: { company: @company },
                                      idempotency_key: "x").plan.digest

    assert_no_difference -> { Project.count } do
      post company_template_installs_path, params: {
        namespace: "acme", slug: "dev-team-sdlc", version: 3, idempotency_key: "p", digest: digest,
        inputs: { review_language: "German" }
      }
    end

    assert_response :redirect
    assert_equal "Install failed: Kind Action steps are not enabled for this company.", flash[:alert]
  end

  test "a plan that moved since the page was rendered answers 409 with the plan to review again" do
    sign_in_as(@user)

    assert_no_difference -> { Project.count } do
      post company_template_installs_path, params: { namespace: "acme", slug: "dev-team-sdlc", version: 3, idempotency_key: "p", digest: "stale" }
    end

    assert_response :conflict
    assert_inertia_component "Templates/InstallPage"
    assert_inertia_props { |props| props[:plan][:digest].present? && props[:error].include?("review it again") }
  end

  test "a viewer cannot open the install page" do
    viewer = create(:user, :viewer, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(viewer)

    get new_company_template_install_path(namespace: "acme", slug: "dev-team-sdlc")

    assert_response :redirect
    assert_equal "You are not authorized to perform this action.", flash[:alert]
  end
end
