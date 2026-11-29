# frozen_string_literal: true

require "application_system_test_case"

class WorkflowCanvasWiringTest < ApplicationSystemTestCase
  include BrowserConsole

  REGION = { "name" => "region", "label" => "Region", "type" => "aixle/string@1", "required" => true, "default" => "EU" }.freeze

  setup do
    @aria_label = Capybara.enable_aria_label
    Capybara.enable_aria_label = true
    @s = WorkflowCanvasScenario.new.build(inputs: [ REGION ])
    @draft = @s.insert_block("aixle/draft-with-agent@1", at: { "x" => 0, "y" => 0 })
    @summary = @s.insert_block("aixle/summarize-text@1", at: { "x" => 420, "y" => 0 })
    @count = @s.insert_block(@s.stamp_count_block, at: { "x" => 420, "y" => 300 })
    @legacy = @s.insert_block("aixle/dataset-summary@1", at: { "x" => 0, "y" => 300 }, stored: false,
                                                         bindings: { "data" => "a,b\n1,2", "question" => "totals" })
    @old_wait = @s.add_step(name: "Old wait", kind: "wait", kind_config: { "delay_seconds" => 60 }, position: 99, at: { "x" => 840, "y" => 0 })
    sign_in_with_browser(@s.user)
    @canvas = WorkflowCanvasPage.new.open(@s)
  end

  teardown { Capybara.enable_aria_label = @aria_label }

  test "ports refuse a mismatch, bind by keyboard and from Start, and come apart again" do
    within(@canvas.node("start")) do
      assert_text "Schedule"
      assert_text "Manual"
      assert_text "Region"
    end
    @canvas.fit_view
    starts = all("[data-testid^='handle:start:out:ctx:']", count: 11)
    starts.each { |h| assert_not h.obscured?, "#{h['data-testid']} is covered" }

    click_button "Collapse Draft with an agent"
    assert_selector @canvas.group_selector("Draft with an agent")
    @canvas.drag_pointer(@canvas.handle(@draft, :out, "draft"), @canvas.handle(@count, :in, "count"))
    assert_text "This input takes a number, but the output is a file."
    assert_no_selector @canvas.edge_selector("bind:#{@count}.count")

    bind = find_button("Bind text of Summarize text with an agent to…")
    @canvas.press(bind, :Enter)
    @canvas.press(find("[role='menuitem']", text: "Start: The day it fired (aixle/date@1)"), :Enter)
    assert_selector "#{@canvas.edge_selector("bind:#{@summary}.text")}[aria-label='Start feeds text of Summarize text with an agent']"

    @canvas.drag_pointer(@canvas.start_handle("input.region"), @canvas.handle(@count, :in, "title"))
    assert_selector @canvas.edge_selector("bind:#{@count}.title")

    click_button "Expand Draft with an agent"
    assert_selector @canvas.node_selector("frame:#{@draft}")
    @canvas.fit_view
    edge_handle = @canvas.handle(@draft, :out, "draft")
    assert_not edge_handle.obscured?, "the frame-edge out handle is covered"
    @canvas.drag_pointer(edge_handle, @canvas.handle(@count, :in, "notes"))
    assert_selector @canvas.edge_selector("bind:#{@count}.notes")

    find("span[role='group']", text: "Inputs fixed when inserted").hover
    assert_text "This block was inserted before inputs could be reconnected"
    assert_no_button "Bind data of Clean and summarize a dataset to…"

    @canvas.remove_edge("bind:#{@count}.title")
    assert_no_selector @canvas.edge_selector("bind:#{@count}.title")

    @canvas.press(@canvas.node(@old_wait.id), :Delete)
    within(find("[role='dialog']", text: "Remove Session")) { click_button "Remove" }
    assert_no_selector @canvas.node_selector(@old_wait.id)

    @canvas.save!
    producer = @s.members(@draft).sole
    @s.members(@summary).each { |step| assert_equal({ "context" => "period.day" }, step.port_bindings["text"]) }
    @s.members(@count).each do |step|
      assert_equal [ "notes" ], step.port_bindings.keys
      assert_equal({ "step" => producer.id, "file" => "draft.md" }, step.port_bindings.dig("notes", "output"))
    end
    @s.members(@legacy).each { |step| assert_nil step.port_bindings }
    assert_not(@s.workflow.visible_steps.any? { |step| step.name == "Old wait" })
  end
end
