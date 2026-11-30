# frozen_string_literal: true

require "test_helper"

# The Monthly Report pilot (catalog/templates/aixle-pilots/monthly-report), loaded into the local catalog the way the
# first-wave connectors are, installed with its four connector packages and walked for one client at a time.
class Templates::PilotMonthlyReportTest < ActiveSupport::TestCase
  include CompositeHelper
  include CanvasTemplateHelper

  CATALOG = Rails.root.join("catalog")
  CONNECTORS = %w[google-analytics-4 google-search-console google-drive-docs slack].freeze
  FIXTURES = Rails.root.join("test/fixtures/files/pilots")
  INPUTS = { "client_name" => "Acme", "ga4_property" => "123456789", "search_console_site" => "sc-domain:acme.test",
             "slack_channel" => "C0123456789" }.freeze
  SECRETS = %w[GOOGLE_CLIENT_ID GOOGLE_CLIENT_SECRET SLACK_CLIENT_ID SLACK_CLIENT_SECRET].to_h { |name| [ name, { "value" => "fake-#{name.downcase}" } ] }.freeze

  setup do
    @admin = create(:user, :employee, :onboarding_completed)
    @company = @admin.companies.first
    @project = create(:project, company: @company, owner: @admin)
    @ana = create(:user, company: @company)
    @project.add_collaborator(@ana)
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
    Catalog::LocalFirstWave.load!(root: CATALOG)
  end

  def package = Templates::Package.from_directory(CATALOG.join("templates/aixle-pilots/monthly-report"))

  def connector_package(slug) = Templates::Package.from_directory(CATALOG.join("templates/aixle-connectors", slug))

  def version = PackageVersion.public_catalog.find_by!(namespace: "aixle-pilots", slug: "monthly-report", version: 1)

  def session = @session ||= UserSession.start!(user: @admin)

  def install!(inputs: INPUTS, project: @project)
    result = Templates::Installer.new(package_version: version, user: @admin, target: { project: project }, idempotency_key: SecureRandom.hex(4),
                                      reviewer: Authoring::Review.web_reviewer(user_session: session), inputs: inputs, secret_bindings: SECRETS).apply
    records = result.created_records
    Authoring::Review.approve!(records, user_session: session, project: project,
                                        expected_digests: records.to_h { |record| [ record, Authoring::Review.digest_for(record) ] })
    result
  end

  def workflow = @project.workflows.sole

  def fixture(name) = JSON.parse(FIXTURES.join("#{name}.json").read).except("_note")

  def rest_result(name) = Rest::OperationCaller::Result.new(ok: true, structured: fixture(name), status: 200, config_item_names: [])

  def operation(connector, name) = ApiOperation.joins(:api_connector).merge(ApiConnector.for_project(@project)).find_by!(api_connectors: { name: connector }, name: name)

  def stub_rest(connector, name, arguments, result)
    Rest::OperationCaller.expects(:call).with(has_entries(operation: operation(connector, name), arguments: arguments)).returns(rest_result(result))
  end

  def choose_reviewer(install)
    item = install.setup_items.find_by!(kind: "reviewers")
    Templates::SetupChecklist.new(install, user: @admin).set_reviewers!(item, [ { "type" => "user", "id" => @ana.id } ])
  end

  def asset(run, name) = run.workflow_run_assets.find_by!(name: name).file.read

  test "the package passes the catalog's validation and pins its connector packages" do
    assert_empty Templates::Validator.new(package, public_catalog: false).errors
    assert_equal CONNECTORS.to_h { |slug| [ "aixle-connectors/#{slug}@1", connector_package(slug).digest ] },
                 package.dependencies.to_h { |dependency| [ dependency[:ref], dependency[:digest] ] }
  end

  test "the package carries no secret value and no database id" do
    text = [ package.definition.to_json, package.readme, package.setup_markdown ].join("\n")

    assert_no_match(/Bearer |client_secret|"(?:\w+_)?id":\s*\d/, text)
    assert_equal [], package.definition.fetch("workflows").flat_map { |wf| wf["steps"].flat_map { |step| step.dig("kind_config", "reviewers").to_a } }
  end

  test "the README and SETUP say the template is not verified against the live services" do
    [ package.readme, package.setup_markdown ].each { |text| assert_includes text, "Not verified against the live services yet" }
  end

  test "installing leaves reviewers, the connections and a disabled schedule" do
    install = install!.install

    assert_equal [ "reviewers", *([ "connect" ] * 4) ], install.setup_items.where(kind: %w[reviewers connect]).order(:position).pluck(:kind)
    assert_equal "123456789", Workflows::RunInputs.declared(workflow).find { |input| input.name == "ga4_property" }.default
    assert_not workflow.trigger_bindings.sole.enabled
  end

  test "the installed workflow re-exports with the same nodes, wiring settings and a valid package" do
    choose_reviewer(install!.install)
    approval = workflow.steps.find_by!(kind: "approval")
    exported = Templates::Exporter.new(project: @project, namespace: "aixle-pilots", slug: "monthly-report-again", name: "Monthly report", include_board: false,
                                       public_catalog: false, reviewer_labels: { approval.id => "Account manager" }).call
    steps = ->(definition) { definition.dig("workflows", 0, "steps").index_by { |step| step["name"] } }
    shared = %w[composite canvas_position on_failure]
    config = %w[target effect block output_name expression output_format]

    original, again = steps.(package.definition), steps.(exported.package.definition)
    renamed = again.to_h { |name, step| [ step["key"], original.fetch(name)["key"] ] }
    original_keys = lambda do |value|
      JSON.parse(renamed.reduce(value.to_json) { |json, (new, old)| json.gsub("{{output:#{new}:", "{{output:#{old}:").gsub("\"step\":\"#{new}\"", "\"step\":\"#{old}\"") })
    end

    assert_equal original.keys, again.keys
    original.each do |name, step|
      assert_equal step.slice(*shared).compact.merge("on_failure" => step.fetch("on_failure", "fail")), again.fetch(name).slice(*shared), name
      assert_equal step["kind_config"].to_h.slice(*config), again.fetch(name)["kind_config"].to_h.slice(*config), name
      assert_equal [ step["kind_config"].to_h["arguments"] ], [ original_keys.(again.fetch(name)["kind_config"].to_h["arguments"]) ], name
      assert_equal [ step["port_bindings"] ], [ original_keys.(again.fetch(name)["port_bindings"]) ], name
    end
    assert_equal({ "label" => "Account manager", "required" => true }, again.fetch("Review the KPI narrative").dig("kind_config", "reviewer_placeholder"))
    assert_empty Templates::Validator.new(exported.package, public_catalog: false).errors
  end

  test "a manual run for another client reports last month for that client" do
    choose_reviewer(install!.install)
    review = workflow.steps.find_by!(kind: "approval")
    create(:agent_credential, user: @admin, company: @company)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    TemporalService.stubs(:workflow_open?).returns(false)
    TemporalService.stubs(:send_signal).returns({ ok: true })

    run = travel_to(Time.utc(2026, 12, 3, 10)) do
      WorkflowService.enqueue(workflow: workflow, project: @project, user: @admin, source: :web,
                              inputs: { "client" => "Beta", "ga4_property" => "987654321", "search_console_site" => "sc-domain:beta.test" })
    end
    assert_empty run.errors.full_messages
    steps = workflow.steps.not_deleted.index_by(&:name)
    assert_empty [ review, steps.fetch("Take the document id"), steps.fetch("Add the report to the Doc") ].map(&:id) - steps.fetch("Post to Slack").depends_on_step_ids
    start = lambda do |name|
      step_run = run.step_runs.find_by!(step: steps.fetch(name))
      Actions::Pipeline.start(step_run: step_run, kind_config: step_run.step.kind_config, depends_on_step_ids: step_run.step.depends_on_step_ids)
      step_run.reload
    end

    ranges = [ { "startDate" => "2026-11-01", "endDate" => "2026-11-30", "name" => "last_month" },
               { "startDate" => "2026-10-01", "endDate" => "2026-10-31", "name" => "prior_month" } ]
    metrics = [ { "name" => "sessions" }, { "name" => "totalUsers" }, { "name" => "conversions" } ]
    stub_rest("Google Analytics 4", "run_report",
              { "path" => { "property_id" => "987654321" },
                "body" => { "dateRanges" => ranges.first(1), "metrics" => [ { "name" => "sessions" } ], "dimensions" => [ { "name" => "pagePath" } ],
                            "orderBys" => [ { "metric" => { "metricName" => "sessions" }, "desc" => true } ], "limit" => 10 } },
              "ga4_monthly_report")
    stub_rest("Google Analytics 4", "run_report",
              { "path" => { "property_id" => "987654321" }, "body" => { "dateRanges" => ranges, "metrics" => metrics, "keepEmptyRows" => true } }, "ga4_monthly_totals")
    stub_rest("Google Search Console", "query_search_analytics",
              { "path" => { "site_url" => "sc-domain:beta.test" },
                "body" => { "startDate" => "2026-11-01", "endDate" => "2026-11-30", "dimensions" => [ "query" ], "rowLimit" => 10 } },
              "gsc_query_search_analytics")
    states = [ "GA4 top pages", "GA4 totals", "Search Console", "Total the months", "Compute the KPIs" ].map { |name| start.(name).state }
    assert_equal [ "completed" ] * 5, states
    kpis = JSON.parse(asset(run, "kpis.txt"))
    assert_equal({ "sessions" => 200, "users" => 110, "conversions" => 7 }, kpis.dig("ga4", "last_month"))
    assert_equal({ "sessions" => 160, "users" => 90, "conversions" => 0 }, kpis.dig("ga4", "prior_month"))
    assert_in_delta 25.0, kpis.dig("ga4", "pct_change", "sessions")
    assert_in_delta 22.2, kpis.dig("ga4", "pct_change", "users")
    assert_nil kpis.dig("ga4", "pct_change", "conversions")
    assert_equal [ [ "/", 100 ], [ "/pricing", 50 ], [ "/blog", 30 ] ], kpis["top_pages"].map { |page| page.values_at("page", "sessions") }
    assert_equal [ [ "acme widgets", 30, 400 ], [ "acme pricing", 12, 150 ] ], kpis["top_queries"].map { |query| query.values_at("query", "clicks", "impressions") }

    write = run.step_runs.find_by!(step: steps.fetch("Write the KPI narrative"))
    write.update!(state: "completed")
    Actions::OutputWriter.write!(step_run: write, name: "kpi-narrative.md", payload: "Sessions grew 25% for Beta.")
    approval = run.step_runs.find_by!(step: review)
    approval.update!(state: "waiting_input", reviewer_user_ids: Approvals::Deciders.resolve(@project, review.reload.kind_config["reviewers"]))
    assert_equal({ ok: true }, WorkflowService.resolve_approval(step_run: approval, user: @ana, decision: :approve))

    stub_rest("Google Docs", "create_document", { "body" => { "title" => "Monthly report: Beta 2026-11-01" } }, "docs_create_document")
    assert_equal "completed", start.("Create the Google Doc").state
    assert_equal "completed", start.("Take the document id").state
    assert_equal "doc-beta-0001", asset(run, "document_id.txt")

    stub_rest("Google Docs", "append_to_document",
              { "path" => { "document_id" => "doc-beta-0001" },
                "body" => { "requests" => [ { "insertText" => { "location" => { "index" => 1 }, "text" => "Sessions grew 25% for Beta." } } ] } },
              "docs_append_to_document")
    stub_rest("Slack", "post_message",
              { "body" => { "channel" => "C0123456789",
                            "text" => "The Beta monthly report is ready: https://docs.google.com/document/d/doc-beta-0001/edit" } },
              "slack_post_message")
    assert_equal [ "completed" ] * 2, [ start.("Add the report to the Doc"), start.("Post to Slack") ].map(&:state)
  end

  test "a blank Slack channel fails the post before any call, and the step is set to skip so the run goes on" do
    install!(inputs: INPUTS.merge("slack_channel" => ""))
    create(:agent_credential, user: @admin, company: @company)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    TemporalService.stubs(:workflow_open?).returns(false)
    run = WorkflowService.enqueue(workflow: workflow, project: @project, user: @admin, source: :web, inputs: {})
    post = workflow.steps.find_by!(name: "Post to Slack")
    run.step_runs.where(step: post.depends_on_step_ids).update_all(state: "completed")
    step_run = run.step_runs.find_by!(step: post)
    Rest::OperationCaller.expects(:call).never

    Actions::Pipeline.start(step_run: step_run, kind_config: post.kind_config, depends_on_step_ids: post.depends_on_step_ids)

    assert_equal [ nil, "failed", "skip" ], [ run.shared_context.dig("input", "slack_channel"), step_run.reload.state, post.on_failure ]
  end


  test "the KPI expression gives an empty query list when Search Console returns no rows" do
    expression = package.definition.dig("workflows", 0, "steps").find { |step| step["key"] == "kpis" }.dig("kind_config", "expression")

    outcome = Transforms::Evaluator.call(expression: expression, format: "text",
                                         inputs: { "totals" => { "last_month" => {} }, "pages" => fixture("ga4_monthly_report"), "gsc" => fixture("gsc_query_search_analytics_empty") })
    kpis = JSON.parse(outcome.value)

    assert_nil outcome.error
    assert_equal [], kpis["top_queries"]
    assert_equal %w[/ /pricing /blog], kpis["top_pages"].pluck("page")
  end

  test "the totals expression gives no percentage, and does not fail, for a month with no traffic" do
    expression = package.definition.dig("workflows", 0, "steps").find { |step| step["key"] == "totals" }.dig("kind_config", "expression")
    row = ->(range, *values) { { "dimensionValues" => [ { "value" => range } ], "metricValues" => values.map { |value| { "value" => value } } } }
    totals = { "rows" => [ row.("last_month", "40", "30", "2"), row.("prior_month", "0", "0", "0") ] }

    outcome = Transforms::Evaluator.call(expression: expression, format: "json", inputs: { "totals" => totals })

    assert_nil outcome.error
    assert_equal({ "sessions" => nil, "users" => nil, "conversions" => nil }, outcome.value["pct_change"])
  end
end
