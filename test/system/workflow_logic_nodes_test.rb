# frozen_string_literal: true

require "application_system_test_case"

class WorkflowLogicNodesTest < ApplicationSystemTestCase
  include BrowserConsole

  setup do
    @s = WorkflowCanvasScenario.new.build(schedule: false, logic: true)
    @s.add_step(name: "Collect the numbers", at: { "x" => 0, "y" => 0 }, instructions: "Collect the weekly numbers")
    @linkedin = @s.add_step(name: "Post to LinkedIn", at: { "x" => 700, "y" => 0 }, instructions: "Post the digest to LinkedIn")
    @x = @s.add_step(name: "Post to X", at: { "x" => 700, "y" => 260 }, instructions: "Post the digest to X")
    sign_in_with_browser(@s.user)
  end

  test "a condition wires then and else, and the run page says which branch was skipped" do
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
  end
end
