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
  OUTPUTS_PREFIX = "store/system-test-run-outputs"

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

  # A run with a step run per step in `states`, and `outputs` as files the given steps produced:
  # `{ step => [ [name, content_type, bytes] ] }`. As in production, only an agent step run records the version it
  # launched.
  def add_run(states:, outputs: {})
    version = @workflow.reload.latest_version
    run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
    step_runs = states.to_h do |step, (state, attrs)|
      [ step, create(:step_run, state, workflow_run: run, step: step, workflow_version: (version if step.kind_agent?), **attrs.to_h) ]
    end
    outputs.each do |step, files|
      files.each do |name, content_type, bytes|
        asset = run.workflow_run_assets.new(name: name, content_type: content_type, file_size: bytes.bytesize,
                                            produced_by_step_run: step_runs.fetch(step))
        asset.file = WorkflowRunAssetUploader.upload(StringIO.new(bytes), :store, metadata: { "filename" => name })
        asset.save!
      end
    end
    [ run, step_runs ]
  end

  # The test storage keeps files in memory, where no URL reaches them. On disk under public/ the Rails
  # download path redirects to a file the test server serves, as it redirects to S3 in production.
  def serve_run_outputs
    require "shrine/storage/file_system"
    @memory_store = WorkflowRunAssetUploader.storages[:store]
    WorkflowRunAssetUploader.storages[:store] = Shrine::Storage::FileSystem.new("public", prefix: OUTPUTS_PREFIX)
  end

  def stop_serving_run_outputs
    WorkflowRunAssetUploader.storages[:store] = @memory_store if @memory_store
    FileUtils.rm_rf(Rails.public_path.join(OUTPUTS_PREFIX))
  end

  def members(instance)
    @workflow.reload.visible_steps.select { |step| step.composite.to_h["instance"] == instance }
  end
end
