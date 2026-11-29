# frozen_string_literal: true

require "application_system_test_case"

class WorkflowRunFormTest < ApplicationSystemTestCase
  include BrowserConsole

  INPUTS = [
    { "name" => "amount", "label" => "Amount", "type" => "aixle/number@1", "required" => true },
    { "name" => "starts_at", "label" => "Starts at", "type" => "aixle/datetime@1", "required" => true },
    { "name" => "region", "label" => "Region", "type" => "aixle/string@1", "required" => true, "default" => "EU" }
  ].freeze

  setup do
    @s = WorkflowCanvasScenario.new.build(inputs: INPUTS, schedule: false)
    @s.add_step(name: "Collect notes", at: { "x" => 0, "y" => 0 }, instructions: "Collect the notes")
    create(:agent_credential, user: @s.user, company: @s.company)
    TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
    sign_in_with_browser(@s.user)
  end

  test "the run form sends a number typed key by key and a date and time with the browser's offset" do
    visit "/company/#{@s.company.slug}/projects/#{@s.project.id}/workflows/#{@s.workflow.id}/builder"
    WorkflowCanvasPage.new.emulate!(time_zone: "Europe/Madrid")
    click_button "Run", exact_text: true

    within(find("[role='dialog']", text: "Run: Weekly digest")) do
      assert_button "Run workflow", disabled: true
      amount = find_field("Amount")
      amount.send_keys("1", ".")
      assert_field "Amount", with: "1."
      amount.send_keys("5")
      assert_field "Amount", with: "1.5"
      fill_in "Starts at", with: "2026-12-01T09:30"
      assert_field "Region", with: "EU"
      click_button "Run workflow"
    end

    assert_current_path %r{/workflow_runs/\d+\z}, wait: 10
    assert_text "Weekly digest", wait: 10
    assert_equal 1, WorkflowRun.count
    assert_equal({ "amount" => 1.5, "starts_at" => "2026-12-01T09:30:00+01:00", "region" => "EU" },
                 WorkflowRun.order(:id).last.shared_context["input"])
  end
end
