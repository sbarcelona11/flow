# frozen_string_literal: true

require "test_helper"

# Export a canvas workflow as a v2 package, validate it, install it into another project and compare.
class Templates::CanvasRoundTripTest < ActiveSupport::TestCase
  include CanvasTemplateHelper
  include PackageHelper

  REPORT = { "rows" => [ { "metric" => "sessions", "value" => 120 } ] }.freeze

  setup do
    @scenario = WorkflowCanvasScenario.new.build
    @user = @scenario.user
    @source = @scenario.project
    @company = @scenario.company
    @workflow = build_canvas_workflow(@scenario).workflow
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

  def start_transform(workflow, step)
    run = create(:workflow_run, :running, project: workflow.scope, workflow: workflow, user: @user)
    upstream = workflow.steps.not_deleted.find_by!(name: "GA4")
    Actions::OutputWriter.write!(step_run: create(:step_run, workflow_run: run, step: upstream, state: :completed), name: "ga4.json", payload: REPORT)
    step_run = create(:step_run, workflow_run: run, step: step)
    Actions::Pipeline.start(step_run: step_run, kind_config: step.kind_config, depends_on_step_ids: step.depends_on_step_ids)
    [ step_run.reload, run ]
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

  test "a re-export of the installed workflow equals the package except for the placeholder" do
    first = export.package.definition
    install!(first)
    [ ApiConnector.for_project(@target), ApiOperation.where(api_connector: ApiConnector.for_project(@target)) ].each do |rows|
      rows.update_all(enabled: true, reviewed_at: Time.current)
    end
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
    @workflow.reload

    assert_raises(ActiveRecord::RecordInvalid, Templates::Planner::NotInstallable) { install!(definition) }

    assert_equal [ 0, 0, 0 ], [ @target.workflows.count, @target.template_installs.count, TriggerBinding.where(project: @target).count ]
  end

  test "running the installed copy gives the source's Transform output" do
    source_run, source_workflow_run = start_transform(@workflow, steps_by_name(@workflow)["KPIs"])
    installed = installed_workflow
    copy_run, copy_workflow_run = start_transform(installed, steps_by_name(installed)["KPIs"])

    assert_equal [ "completed", "completed" ], [ source_run.state, copy_run.state ]
    assert_equal source_workflow_run.workflow_run_assets.find_by!(name: "kpis.txt").file.read,
                 copy_workflow_run.workflow_run_assets.find_by!(name: "kpis.txt").file.read
  end
end
