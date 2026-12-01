# frozen_string_literal: true

require "application_system_test_case"

class WorkflowLogicNodesTest < ApplicationSystemTestCase
  include BrowserConsole

  setup do
    @s = WorkflowCanvasScenario.new.build(schedule: false, logic: true)
    @s.add_step(name: "Collect the numbers", at: { "x" => 0, "y" => 0 }, instructions: "Collect the weekly numbers",
                output_asset_specs: [ { "name" => "numbers.md", "asset_type" => "file", "required" => true } ])
    @body = create(:workflow, scope: @s.project, name: "Client report",
                              config: { "inputs" => [ { "name" => "client_name", "label" => "Client", "type" => "aixle/string@1", "required" => true } ] })
    @report = create(:step, workflow: @body, name: "Write the report", position: 1,
                            output_asset_specs: [ { "name" => "report.md", "asset_type" => "file", "required" => true } ])
    @linkedin = @s.add_step(name: "Post to LinkedIn", at: { "x" => 700, "y" => 0 }, instructions: "Post the digest to LinkedIn")
    @x = @s.add_step(name: "Post to X", at: { "x" => 700, "y" => 260 }, instructions: "Post the digest to X")
    sign_in_with_browser(@s.user)
  end

  test "a condition wires then and else, and a Run a workflow node picks a body, maps an input and its child run links back" do
    canvas = WorkflowCanvasPage.new.open(@s)
    canvas.add_node("Condition")
    assert_text "Waits for Collect the numbers to complete before starting."
    fill_in "Condition", with: "`true`"
    canvas.fit_view
    assert_selector "[aria-label='Then branch of Condition']"
    assert_selector "[aria-label='Else branch of Condition']"

    canvas.connect_branch(from: "Condition", branch: "then", to: "Post to LinkedIn")
    canvas.connect_branch(from: "Condition", branch: "else", to: "Post to X")
    assert_equal "then", canvas.edge_label(from: "Condition", to: "Post to LinkedIn")
    assert_equal "else", canvas.edge_label(from: "Condition", to: "Post to X")
    canvas.save!(live: false)

    condition = @s.workflow.reload.visible_steps.find { |step| step.kind_config.to_h["target"] == "condition" }
    assert_equal({ condition.id.to_s => "then" }, @linkedin.reload.branch_dependencies)
    assert_equal({ condition.id.to_s => "else" }, @x.reload.branch_dependencies)

    visit current_url
    canvas.wait_until_ready
    assert_equal "else", canvas.edge_label(from: "Condition", to: "Post to X")

    run = create(:workflow_run, :completed, workflow: @s.workflow, project: @s.project, user: @s.user)
    create(:step_run, :completed, workflow_run: run, step: condition, branch_verdict: "then")
    create(:step_run, :completed, workflow_run: run, step: @linkedin)
    create(:step_run, :skipped, workflow_run: run, step: @x, skip_reason: "Branch not taken (Condition)")
    visit "/company/#{@s.company.slug}/projects/#{@s.project.id}/workflow_runs/#{run.id}"

    assert_text "Took then"
    click_button "Expand skipped session 2"
    assert_text "Branch not taken (Condition)"

    canvas.open(@s)
    canvas.step_node("Collect the numbers").click
    canvas.add_node("Run a workflow")
    canvas.pick("Workflow to run", "Client report")
    assert_text "Effect: read (from Client report)"
    fill_in "Client value", with: "Acme"
    check "Write the report: report.md", allow_label_click: true
    canvas.save!(live: false)

    node = @s.workflow.reload.visible_steps.find { |step| step.kind == "run_workflow" }
    assert_equal({ "workflow_id" => @body.id, "inputs" => { "client_name" => { "literal" => "Acme" } },
                   "collect" => [ { "step_key" => @report.id.to_s, "output_name" => "report.md" } ], "output_name" => "run" },
                 node.kind_config)

    parent = create(:workflow_run, :running, workflow: @s.workflow, project: @s.project, user: @s.user)
    node_run = create(:step_run, :completed, workflow_run: parent, step: node)
    child = create(:workflow_run, :completed, workflow: @body, project: @s.project, user: @s.user,
                                              parent_step_run: node_run, root_run_id: parent.id, source: "parent_step")
    runs = "/company/#{@s.company.slug}/projects/#{@s.project.id}/workflow_runs"
    visit "#{runs}/#{parent.id}"
    click_link "Ran Client report"
    assert_current_path "#{runs}/#{child.id}"

    click_link "Started by Weekly digest (run ##{parent.id})"
    assert_current_path "#{runs}/#{parent.id}"
  end
end
