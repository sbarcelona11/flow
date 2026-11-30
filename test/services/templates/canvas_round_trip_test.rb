# frozen_string_literal: true

require "test_helper"

# Export a canvas workflow as a v2 package, validate it, install it into another project and compare.
class Templates::CanvasRoundTripTest < ActiveSupport::TestCase
  include CanvasTemplateHelper
  include PackageHelper

  REPORT = JSON.parse(Rails.root.join("test/fixtures/files/pilots/ga4_run_report.json").read).freeze

  setup do
    @scenario = WorkflowCanvasScenario.new.build
    @user = @scenario.user
    @source = @scenario.project
    @company = @scenario.company
    canvas = build_canvas_workflow(@scenario)
    @workflow = canvas.workflow
    canvas.kpis.update_columns(kind_config: canvas.kpis.kind_config.merge("expression" => "join(', ', report.rows[?value > `10`].metric)"))
    @target = create(:project, company: @company, owner: @user)
    resolve_hosts_publicly!
  end

  def export(slug: "monthly-kpis")
    Templates::Exporter.new(project: @source, namespace: @company.slug, slug: slug, name: "Monthly KPIs", include_board: false, public_catalog: false).call
  end

  def web_reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))

  def installer(definition = export.package.definition, key: "k1")
    package = Templates::Package.new(definition: definition)
    version = record_version(package, company: @company, publisher: @user)
    Templates::Installer.new(package_version: version, user: @user, target: { project: @target }, idempotency_key: key, reviewer: web_reviewer)
  end

  def install!(definition = export.package.definition)
    installer(definition).apply
  end

  def installed_workflow(result = install!) = result.project.workflows.sole

  def approve_installed_connector
    connector = ApiConnector.for_project(@target)
    [ connector, ApiOperation.where(api_connector: connector) ].each { |rows| rows.update_all(enabled: true, reviewed_at: Time.current) }
  end

  # Runs GA4 (the REST operation, its caller stubbed with the recorded report) and then the Transform, as a run would.
  def run_kpis(workflow)
    steps = steps_by_name(workflow)
    run = create(:workflow_run, :running, project: workflow.scope, workflow: workflow, user: @user,
                 shared_context: { "input" => { "client" => "Acme", "ga4_property" => "123" } })
    [ steps["GA4"], steps["KPIs"] ].map do |step|
      step_run = create(:step_run, workflow_run: run, step: step)
      Actions::Pipeline.start(step_run: step_run, kind_config: step.kind_config, depends_on_step_ids: step.depends_on_step_ids)
      step_run.reload
    end.push(run)
  end

  test "the exported package validates" do
    package = export.package
    assert_empty Templates::Validator.new(package, public_catalog: false).errors
  end

  test "the round trip keeps nodes, wiring, run form and Start outputs" do
    @workflow.trigger_bindings.update_all(enabled: false)
    installed = installed_workflow
    source, copy = steps_by_name(@workflow), steps_by_name(installed)

    assert_equal source.keys.sort, copy.keys.sort
    assert_equal source.transform_values(&:canvas_position), copy.transform_values(&:canvas_position)
    assert_equal source["Write the KPI narrative"].composite.slice("ref", "node"), copy["Write the KPI narrative"].composite.slice("ref", "node")
    assert_not_equal source["Write the KPI narrative"].composite["instance"], copy["Write the KPI narrative"].composite["instance"]
    assert_equal copy["Write the KPI narrative"].composite["instance"], copy["Review"].composite["instance"]
    write = copy["Write the KPI narrative"]
    assert_equal({ "output" => { "step" => copy["KPIs"].id, "file" => "kpis.txt" }, "creates_dependency" => true }, write.port_bindings["metrics"])
    assert_equal write.port_bindings, copy["Review"].port_bindings
    assert_equal @workflow.config["inputs"], installed.config["inputs"]
    assert_equal Triggers::OutputCatalog.for_workflow(@workflow).map(&:key).sort, Triggers::OutputCatalog.for_workflow(installed).map(&:key).sort
    assert_nil copy["Review"].kind_config["reviewers"]
    assert_equal [ false, false ], [ copy["Review"].kind_config["notify"], installed.trigger_bindings.sole.enabled ]
    assert_nothing_raised { Modules::PortBindings.verify!(installed) }
  end

  test "an installed Transform's expression and arguments read the installed steps" do
    definition = export.package.definition
    transform = definition["workflows"][0]["steps"].find { |s| s["key"] == "kpis" }
    transform["kind_config"]["expression"] = "report || '{{output:ga4:ga4.json}}'"

    kpis = steps_by_name(installed_workflow(install!(definition)))["KPIs"]

    assert_equal "report || '{{output:#{kpis.depends_on_step_ids.sole}:ga4.json}}'", kpis.kind_config["expression"]
    assert_equal "{{output:#{kpis.depends_on_step_ids.sole}:ga4.json}}", kpis.kind_config["arguments"]["report"]
  end

  test "a run input's default takes the value typed on the install page" do
    definition = export.package.definition
    definition["inputs"] = [ { "key" => "property", "label" => "Property", "type" => "string" } ]
    definition["workflows"][0]["run_inputs"][1]["default"] = "{{inputs.property}}"
    package = Templates::Package.new(definition: definition)
    version = record_version(package, company: @company, publisher: @user)

    result = Templates::Installer.new(package_version: version, user: @user, target: { project: @target }, idempotency_key: "k9",
                                      reviewer: web_reviewer, inputs: { "property" => "987654321" }).apply

    assert_equal "987654321", result.project.workflows.sole.config["inputs"].find { |input| input["name"] == "ga4_property" }["default"]
  end

  test "installing collects the reviewer placeholder of each approval and never installs reviewers" do
    subject = installer
    result = subject.apply
    review = steps_by_name(installed_workflow(result))["Review"]

    assert_equal [ { step_id: review.id, workflow_id: review.workflow_id, step_name: "Review", label: "Review", required: true } ],
                 subject.reviewer_placeholders
    assert_not review.kind_config.key?("reviewer_placeholder")
    assert_not review.kind_config.key?("reviewers")
  end

  test "installing cleans the reviewer label a package carries" do
    definition = export.package.definition
    review = definition["workflows"][0]["steps"].find { |step| step["key"] == "review" }
    review["kind_config"]["reviewer_placeholder"]["label"] = "Account\u202E manager\u200B"
    subject = installer(definition)
    subject.apply

    assert_equal [ "Account manager" ], subject.reviewer_placeholders.pluck(:label)
  end

  test "a re-export of the installed workflow equals the package except for the placeholder" do
    first = export.package.definition
    install!(first)
    approve_installed_connector
    @source = @target
    again = export(slug: "monthly-kpis-again").package.definition

    assert_equal strip_placeholders(first["workflows"]), strip_placeholders(again["workflows"])
  end

  def strip_placeholders(workflows)
    workflows.deep_dup.each do |workflow|
      workflow["steps"].each { |step| step["kind_config"]&.except!("reviewer_placeholder", "package") }
    end
  end

  test "an install that breaks a save rule leaves nothing behind" do
    definition = export.package.definition
    definition["workflows"][0]["steps"] << { "key" => "send", "name" => "Send", "kind" => "action", "depends_on" => [ "kpis" ],
                                             "kind_config" => { "target" => "http_request", "effect" => "send", "output_name" => "sent.json",
                                                                "arguments" => { "url" => "https://example.com/send" } } }

    assert_raises(ActiveRecord::RecordInvalid, Templates::Planner::NotInstallable) { install!(definition) }

    assert_equal [ 0, 0, 0 ], [ @target.workflows.count, @target.template_installs.count, TriggerBinding.where(project: @target).count ]
  end

  test "running the installed copy gives the source's Transform output" do
    Rest::OperationCaller.stubs(:call).returns(Rest::OperationCaller::Result.new(ok: true, structured: REPORT, status: 200, config_item_names: []))
    installed = installed_workflow
    approve_installed_connector

    source_ga4, source_kpis, source_run = run_kpis(@workflow)
    copy_ga4, copy_kpis, copy_run = run_kpis(installed)

    assert_equal [ "completed" ] * 4, [ source_ga4, source_kpis, copy_ga4, copy_kpis ].map(&:state)
    expected = "sessions, users"
    assert_equal [ expected, expected ], [ source_run, copy_run ].map { |run| run.workflow_run_assets.find_by!(name: "kpis.txt").file.read }
  end

  test "a v1 package's stray composite and reviewer placeholder are ignored" do
    package = Templates::Package.new(definition: {
      "format_version" => 1, "namespace" => @company.slug, "slug" => "gated", "version" => 1, "name" => "Gated",
      "workflows" => [ { "key" => "flow", "name" => "Flow", "steps" => [
        { "key" => "gate", "name" => "Sign off", "kind" => "approval",
          "kind_config" => { "timeout_seconds" => 3600, "on_timeout" => "skip", "reviewer_placeholder" => { "label" => 7, "required" => "yes" } },
          "composite" => { "ref" => "aixle/kpi-narrative@1", "instance" => "i1", "node" => "review" } }
      ] } ]
    })
    version = record_version(package, company: @company, publisher: @user)
    subject = Templates::Installer.new(package_version: version, user: @user, target: { project: @target }, idempotency_key: "k5", reviewer: web_reviewer)

    gate = subject.apply.project.workflows.sole.steps.sole

    assert_equal [ nil, [] ], [ gate.composite, subject.reviewer_placeholders ]
  end

  test "a step that fails to save rolls the whole install back and clears the placeholders" do
    definition = export.package.definition
    definition["workflows"][0]["steps"] << { "key" => "fetch", "name" => "Fetch", "kind" => "action", "depends_on" => [ "kpis" ],
                                             "kind_config" => { "target" => "http_request", "effect" => "read", "output_name" => "page.json",
                                                                "arguments" => { "url" => "https://example.com/data", "q" => "not an argument" } } }
    assert_empty Templates::Validator.new(Templates::Package.new(definition: definition), public_catalog: false).errors
    version = record_version(Templates::Package.new(definition: definition), company: @company, publisher: @user)
    subject = Templates::Installer.new(package_version: version, user: @user, target: { project: @target }, idempotency_key: "k8", reviewer: web_reviewer)

    assert_raises(ActiveRecord::RecordInvalid) { subject.apply }

    assert_equal [ 0, 0, 0, [] ], [ @target.workflows.count, @target.template_installs.count, TriggerBinding.where(project: @target).count,
                                    subject.reviewer_placeholders ]
  end

  test "a Read a URL step installs with its output reference remapped" do
    definition = export.package.definition
    definition["workflows"][0]["steps"] << { "key" => "fetch", "name" => "Fetch", "kind" => "action", "depends_on" => [ "kpis" ],
                                             "kind_config" => { "target" => "http_request", "effect" => "read", "output_name" => "page.json",
                                                                "arguments" => { "url" => "https://example.com/data", "query" => { "q" => "{{output:kpis:kpis.txt}}" } } } }

    steps = steps_by_name(installed_workflow(install!(definition)))

    assert_equal "{{output:#{steps['KPIs'].id}:kpis.txt}}", steps["Fetch"].kind_config.dig("arguments", "query", "q")
  end
end
