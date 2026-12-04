# frozen_string_literal: true

# A project with a workflow open in the builder canvas: an admin who owns the project, a reviewer
# on it, the flags the canvas needs, a scheduled trigger, and helpers to place steps and block
# instances at known canvas positions.
#
#   scenario = WorkflowCanvasScenario.new.build
#   scenario.add_step(name: "Collect notes", at: { "x" => 0, "y" => 0 })
class WorkflowCanvasScenario
  include FactoryBot::Syntax::Methods
  include CompositeHelper

  COUNT_BLOCK = "local/count-report@1"
  LOOKUP_BLOCK = "local/lookup-topic@1"

  attr_reader :company, :user, :reviewer, :project, :workflow

  def build(inputs: [], schedule: true, logic: false)
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @reviewer = create(:user, :onboarding_completed, company: @company, name: "Rita Reviewer")
    @project = create(:project, company: @company, owner: @user)
    @project.add_collaborator(@reviewer)
    enable_company_feature(:workflow_action_steps, @company)
    enable_company_feature(:automations_canvas, @company)
    enable_company_feature(:workflow_control_nodes, @company) if logic
    @workflow = create(:workflow, scope: @project, name: "Weekly digest", config: { "inputs" => inputs })
    if schedule
      create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user, event_type: "schedule.fired",
                               schedule_config: { "cron" => "0 9 * * 1" }, enabled: true)
    end
    self
  end

  def add_step(name:, at:, kind: "agent", **attrs)
    create(:step, workflow: @workflow, name: name, kind: kind, canvas_position: at, **attrs)
  end

  def insert_block(ref, at:, stored: true, bindings: {})
    insertion = Modules::BlockInsertion.new(project: @project, workflow: @workflow, ref: ref, bindings: bindings, stored: stored)
    # BlockInsertion#call refuses the reserved aixle/ namespace (it only takes a reviewed ModuleDefinition), so a built-in block goes through the expander it wraps.
    result = ref.start_with?("aixle/") ? insertion.send(:insert_composite) : insertion.call
    steps = result.steps
    placed = steps.to_h { |step| [ step, step.canvas_position || { "x" => 0, "y" => 0 } ] }
    left = placed.values.map { |position| position["x"] }.min
    top = placed.values.map { |position| position["y"] }.min
    placed.each do |step, position|
      step.update_columns(canvas_position: { "x" => position["x"] - left + at["x"], "y" => position["y"] - top + at["y"] })
    end
    steps.first.composite.to_h["instance"]
  end

  def stamp_count_block
    stamp_composite(
      { "format_version" => 1, "kind" => "block", "namespace" => "local", "slug" => "count-report", "version" => 1,
        "executor" => "composite", "label" => "Count report",
        "ports" => { "in" => { "count" => { "type" => "aixle/number@1" }, "title" => { "type" => "aixle/string@1" },
                               "notes" => { "type" => "aixle/string@1" } },
                     "out" => { "report" => { "type" => "aixle/file@1", "step" => "report", "output" => "report.md" } } },
        "graph" => { "steps" => [ { "key" => "report", "kind" => "agent", "name" => "Write the count report",
                                    "instructions" => "Count {{port:count}} for {{port:title}} with {{port:notes}}",
                                    "output_asset_specs" => [ { "name" => "report.md", "asset_type" => "file", "required" => true } ] } ] } }
    )
    COUNT_BLOCK
  end

  def stamp_lookup_block
    schema = { "type" => "object", "properties" => { "topic" => { "type" => "string" } } }
    create(:mcp_server, :with_tool_schemas, scope: @project, name: "Lookup", snapshot_tools: [
      { "name" => "find_topic", "description" => "Find a topic", "input_schema" => schema, "annotations" => { "readOnlyHint" => true } }
    ])
    stamp_composite(
      { "format_version" => 1, "kind" => "block", "namespace" => "local", "slug" => "lookup-topic", "version" => 1,
        "executor" => "action", "label" => "Look up topic", "effect" => "read",
        "ports" => { "in" => { "topic" => "aixle/string@1" }, "out" => { "result" => "aixle/record@1" } },
        "config" => schema, "uses" => { "transport" => "mcp", "connection" => "Lookup", "operation" => "find_topic" } }
    )
    LOOKUP_BLOCK
  end

  def add_secret(name: "API_TOKEN")
    create(:config_item, :secret, scope: @project, name: name)
  end

  def add_variable(name:)
    create(:config_item, :variable, scope: @project, name: name)
  end

  def add_secret_elsewhere(name:)
    create(:config_item, :secret, scope: create(:project, company: @company, owner: @user), name: name)
  end

  def members(instance)
    @workflow.reload.visible_steps.select { |step| step.composite.to_h["instance"] == instance }
  end
end
