# frozen_string_literal: true

# The canvas workflow the pilot-template tests export and install: GA4 report, a Transform into KPIs, and the built-in
# KPI narrative block (write, then a reviewed approval), with a run form and a monthly schedule.
module CanvasTemplateHelper
  CANVAS_BLOCK = "aixle/kpi-narrative@1"
  CanvasWorkflow = Struct.new(:workflow, :ga4, :kpis, :review, :connector, :operation, keyword_init: true)

  def canvas_run_input(name, **extra)
    { "name" => name, "label" => name.humanize, "type" => "aixle/string@1", "required" => true }.merge(extra.stringify_keys)
  end

  # `scenario` is a built WorkflowCanvasScenario; its project and workflow are the source.
  def build_canvas_workflow(scenario)
    workflow = scenario.workflow
    workflow.update!(config: workflow.config.merge("inputs" => [ canvas_run_input("client"), canvas_run_input("ga4_property", default: "123456789") ]))
    workflow.steps.destroy_all
    TriggerBinding.find_by!(project: scenario.project).update!(schedule_config: { "cron" => "0 9 1 * *", "timezone" => "Europe/Madrid" })
    connector = create(:api_connector, scope: scenario.project, name: "ga4")
    operation = create(:api_operation, api_connector: connector, name: "run_report")
    ga4 = scenario.add_step(name: "GA4", at: { "x" => 0, "y" => 0 }, kind: "action", position: 1,
                            kind_config: { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "read",
                                           "output_name" => "ga4.json", "arguments" => { "property" => "{{context:input.ga4_property}}" } })
    kpis = scenario.add_step(name: "KPIs", at: { "x" => 200, "y" => 0 }, kind: "action", position: 2, depends_on_step_ids: [ ga4.id ],
                             kind_config: { "target" => "transform", "effect" => "read", "output_name" => "kpis.txt", "output_format" => "text",
                                            "expression" => "report", "arguments" => { "report" => "{{output:#{ga4.id}:ga4.json}}" } })
    scenario.insert_block(CANVAS_BLOCK, at: { "x" => 400, "y" => 0 },
                                        bindings: { "metrics" => "{{output:#{kpis.id}:kpis.txt}}", "context" => "{{context:input.client}}" })
    review = workflow.steps.not_deleted.find_by!(kind: "approval")
    review.update_columns(name: "Review", kind_config: review.kind_config.merge("notify" => false, "reviewers" => [ { "type" => "user", "id" => scenario.reviewer.id } ]))
    CanvasWorkflow.new(workflow: workflow, ga4: ga4, kpis: kpis, review: review, connector: connector, operation: operation)
  end

  def steps_by_name(workflow) = workflow.steps.not_deleted.index_by(&:name)
end
