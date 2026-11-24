# frozen_string_literal: true

require "test_helper"

# P6's exit test: a package one company built reaches another company through the public templates repository (faked at
# its client seam), installs with its dependency, and its REST step runs; a package kept in the company catalog never does.
class Packages::CrossCompanyInstallTest < ActionDispatch::IntegrationTest
  include CompositeHelper

  SECRET = "a-company-secret-1"

  setup do
    build_composite_project
    resolve_hosts_publicly!
    @source = @project
    @connector.update!(name: "ProjectX", base_url: "https://api.example.com/projectx/v1", auth_type: "bearer",
                       auth_config: { "config_item_name" => "PROJECTX_TOKEN" })
    create(:config_item, scope: @source, name: "PROJECTX_TOKEN", item_type: :secret, value: SECRET)
    @operation.update!(name: "list_reports", http_method: "GET", path: "/reports", effect: "read",
                       input_schema: { "type" => "object", "properties" => { "query" => { "type" => "object", "properties" => { "limit" => { "type" => "integer" } } } } })
    @block = create(:module_definition, scope: @source, kind: "block", namespace: "local", slug: "list-reports", version: 1,
                                        bound_connection: @connector,
                                        manifest: { "kind" => "block", "namespace" => "local", "slug" => "list-reports", "version" => 1, "label" => "List reports",
                                                    "executor" => "action", "effect" => "read", "ports" => { "in" => {}, "out" => { "reports" => "aixle/string@1" } },
                                                    "config" => @operation.input_schema,
                                                    "uses" => { "transport" => "rest", "connection" => "ProjectX", "operation" => "list_reports" } })
    @writer_a = @user
    @session_a = UserSession.start!(user: @writer_a)

    @company_b = create(:company)
    @writer_b = create(:user, :employee, :onboarding_completed, company: @company_b, password: AuthHelper::TEST_PASSWORD)
    @project_b = create(:project, company: @company_b, owner: @writer_b)
    enable_company_feature(:workflow_action_steps, @company_b)
  end

  def export(project, slug, **options)
    Templates::Exporter.new(project: project, namespace: "acme", slug: slug, name: slug.humanize, include_board: false, **options).call
  end

  def add_to_repository(repository, slug, result)
    repository.put("templates/acme/#{slug}/template.yaml", result.template_yaml)
    result.package.files.each { |path, bytes| repository.put("templates/acme/#{slug}/#{path}", bytes) }
    repository.put("templates/acme/#{slug}/SETUP.md", "# Setup\n\nStore the PROJECTX_TOKEN secret.\n")
    repository.commit!
    Templates::CatalogSync.new(client: repository).call
  end

  def installer(project, template, user:, **options)
    Templates::Installer.new(catalog_template: template, user: user, target: { project: project }, idempotency_key: SecureRandom.hex(4), **options)
  end

  # Company A: publishes the connector and block, installs its own package into a second project, builds the workflow there
  # and publishes that, so the workflow package names the first as its dependency.
  def publish_both_packages
    repository = FakeTemplatesRepository.new
    api = export(@source, "projectx-api", workflow_ids: [], api_connector_ids: [ @connector.id ], module_definition_ids: [ @block.id ])
    add_to_repository(repository, "projectx-api", api)

    consumer = create(:project, company: @company, owner: @writer_a)
    template = CatalogTemplate.find_by_identifier("acme/projectx-api")
    first = installer(consumer, template, user: @writer_a, reviewer: Authoring::Review.web_reviewer(user_session: @session_a),
                                          secret_bindings: { "PROJECTX_TOKEN" => { "value" => SECRET } }).apply
    Authoring::Review.approve!(first.created_records, user_session: @session_a, project: consumer,
                                                       expected_digests: first.created_records.to_h { |record| [ record, Authoring::Review.digest_for(record) ] })
    operation = ApiOperation.find_by!(api_connector: ApiConnector.for_project(consumer).sole, name: "list_reports")
    workflow = create(:workflow, scope: consumer, name: "ProjectX weekly report")
    create(:step, workflow: workflow, name: "Fetch reports", position: 1, kind: "action",
                  kind_config: { "target" => "rest_operation", "api_operation_id" => operation.id, "block" => "acme/list-reports@1",
                                 "effect" => "read", "output_name" => "reports.json", "arguments" => { "query" => { "limit" => 50 } } })
    add_to_repository(repository, "projectx-weekly-report", export(consumer, "projectx-weekly-report", workflow_ids: [ workflow.id ]))
  end

  test "company B installs a workflow package company A published, with its dependency, and the REST step runs" do
    publish_both_packages
    assert_equal [ "acme/projectx-api@1" ], CatalogTemplate.find_by_identifier("acme/projectx-weekly-report").to_package.dependencies.pluck(:ref)
    template = CatalogTemplate.find_by_identifier("acme/projectx-weekly-report")
    digest = installer(@project_b, template, user: @writer_b, secret_bindings: { "PROJECTX_TOKEN" => { "value" => "b-token" } }).plan(require_inputs: false).digest
    sign_in_as(@writer_b)

    post company_template_installs_path, params: {
      namespace: "acme", slug: "projectx-weekly-report", version: 1, project_id: @project_b.id, idempotency_key: "exit-1", digest: digest,
      enable_now: "1", secret_bindings: { "PROJECTX_TOKEN" => { "value" => "b-token" } }
    }

    assert_response :redirect
    assert_equal %w[projectx-api projectx-weekly-report], @project_b.template_installs.order(:slug).pluck(:slug)
    assert_not_includes ApiConnector.for_project(@project_b).pluck(:base_url).to_json, SECRET
    assert_equal [ true ], ApiConnector.for_project(@project_b).map(&:enabled).uniq
    assert_equal "valid", Modules::Registry.new(@project_b).block("acme/list-reports@1").status
    workflow = @project_b.workflows.sole
    assert_empty DataFlow::Check.for_workflow(workflow, project: @project_b).errors

    stub = stub_request(:get, "https://api.example.com/projectx/v1/reports").with(query: { limit: "50" }, headers: { "Authorization" => "Bearer b-token" })
             .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: [ { id: "r1" } ].to_json)
    run = create(:workflow_run, :running, project: @project_b, workflow: workflow, user: @writer_b)
    step = workflow.steps.sole
    step_run = create(:step_run, workflow_run: run, step: step)

    result = Actions::Pipeline.start(step_run: step_run, kind_config: step.kind_config, depends_on_step_ids: [])

    assert_equal({ "mode" => "done", "outcome" => "completed" }, result)
    assert_requested stub
    assert_equal [ { "id" => "r1" } ], JSON.parse(run.workflow_run_assets.sole.file.read)
  end

  def video_installer
    package = Templates::Package.from_directory(Rails.root.join("test/fixtures/files/templates/video-provider"))
    Templates::Installer.new(package_version: record_version(package), user: @writer_b, target: { project: @project_b }, idempotency_key: SecureRandom.hex(4),
                             secret_bindings: { "VIDEO_API_KEY" => { "value" => "b-video-key" } })
  end

  test "company B installs aixle-examples/video-provider with its async section, rate limit and result host intact" do
    video_installer.apply

    connector = ApiConnector.for_project(@project_b).sole
    operation = connector.api_operations.sole
    assert_equal({ "requests" => 5, "per_seconds" => 60, "concurrency" => 2 }, connector.rate_limit)
    assert_equal [ "package", false ], [ connector.origin, connector.enabled ]
    assert_equal [ [ "files.example.com" ], 3600, "Idempotency-Key", "video/mp4" ],
                 [ operation.result_hosts, operation.async_config["deadline_seconds"], operation.async_config["idempotency_header"],
                   operation.async_config.dig("result", "content_types", 0) ]
    assert_equal [ 209_715_200, 10, "body.duration_seconds", "write" ],
                 [ operation.async_config.dig("result", "max_bytes"), operation.unit_cost_cents, operation.quantity_path, operation.effect ]
  end

  test "the permissions summary lists files.example.com as a result host" do
    hosts = video_installer.plan(require_inputs: false).permissions.hosts

    assert_equal [ [ "api.example.com", false ], [ "files.example.com", true ] ], hosts.map { |row| [ row[:host], row[:result_host] ] }
  end

  test "a package published privately in company A can't be seen or installed from company B" do
    row = Packages::Publisher.publish!(project: @source, user_session: @session_a, slug: "projectx-private", name: "ProjectX", version: 1,
                                       api_connector_ids: [ @connector.id ], module_definition_ids: [ @block.id ])
    sign_in_as(@writer_b)

    get new_company_template_install_path(namespace: row.namespace, slug: "projectx-private", version: 1, source: "company", project_id: @project_b.id)
    assert_response :not_found
    post company_template_installs_path, params: { namespace: row.namespace, slug: "projectx-private", version: 1, source: "company",
                                                    project_id: @project_b.id, idempotency_key: "exit-2", digest: "x" }
    assert_response :not_found
    assert_empty @project_b.template_installs
    assert_empty ApiConnector.for_project(@project_b)
    assert_equal [ row ], PackageVersion.for_company(@company).to_a
    assert_empty PackageVersion.for_company(@company_b)
  end
end
