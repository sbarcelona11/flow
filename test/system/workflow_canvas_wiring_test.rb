# frozen_string_literal: true

require "application_system_test_case"

class WorkflowCanvasWiringTest < ApplicationSystemTestCase
  include BrowserConsole

  REGION = { "name" => "region", "label" => "Region", "type" => "aixle/string@1", "required" => true, "default" => "EU" }.freeze
  CUSTOMER = { "name" => "customer", "label" => "Customer", "type" => "aixle/record@1", "required" => false }.freeze

  setup do
    @s = WorkflowCanvasScenario.new.build(inputs: [ REGION, CUSTOMER ])
    @draft = @s.insert_block("aixle/draft-with-agent@1", at: { "x" => 0, "y" => 0 })
    @summary = @s.insert_block("aixle/summarize-text@1", at: { "x" => 420, "y" => 0 })
    @count = @s.insert_block(@s.stamp_count_block, at: { "x" => 420, "y" => 300 })
    @legacy = @s.insert_block("aixle/dataset-summary@1", at: { "x" => 0, "y" => 300 }, stored: false,
                                                         bindings: { "data" => "a,b\n1,2", "question" => "totals" })
    @old_wait = @s.add_step(name: "Old wait", kind: "wait", kind_config: { "delay_seconds" => 60 }, position: 99, at: { "x" => 840, "y" => 0 })
    sign_in_with_browser(@s.user)
    @canvas = WorkflowCanvasPage.new.open(@s, ready_group: "Summarize text with an agent", hold_aixle_blocks: 1)
  end

  teardown { @canvas&.release_held }

  test "ports refuse a mismatch, bind by keyboard and from Start, and come apart again" do
    within(@canvas.node("start")) do
      assert_text "Schedule"
      assert_text "Manual"
      assert_text "Region"
    end
    page.document.synchronize do
      covered = all("[data-testid^='handle:start:out:ctx:']", count: 14).select(&:obscured?)
      raise Capybara::ExpectationNotMet, "#{covered.map { |h| h['data-testid'] }.join(', ')} covered at the default viewport" if covered.any?
    end

    click_button "Collapse Draft with an agent"
    assert_selector @canvas.group_selector("Draft with an agent")
    @canvas.drag_pointer(@canvas.handle(@summary, :out, "summary"), @canvas.handle(@count, :in, "count"))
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
    page.document.synchronize { raise Capybara::ExpectationNotMet, "the frame-edge out handle is covered" if edge_handle.obscured? }
    @canvas.drag_pointer(edge_handle, @canvas.handle(@count, :in, "notes"))
    assert_selector @canvas.edge_selector("bind:#{@count}.notes")

    @canvas.node("group:#{@legacy}").find("span[role='group']", text: "Inputs fixed when inserted").hover
    assert_text "This block was inserted before inputs could be reconnected"
    assert_no_button "Bind data of Clean and summarize a dataset to…"

    @canvas.press(@canvas.node(@old_wait.id), :Delete)
    within(find("[role='dialog']", text: "Remove Session")) { click_button "Remove" }
    assert_no_selector @canvas.node_selector(@old_wait.id)

    @canvas.save!
    producer = @s.members(@draft).sole
    summarizer = @s.members(@summary).sole
    assert_equal({ "context" => "period.day" }, summarizer.port_bindings["text"])
    assert_not_empty @s.members(@count)
    @s.members(@count).each do |step|
      assert_equal %w[notes title], step.port_bindings.keys.sort
      assert_equal({ "context" => "input.region" }, step.port_bindings["title"])
      assert_equal({ "step" => producer.id, "file" => "draft.md" }, step.port_bindings.dig("notes", "output"))
      assert_equal [ producer.id ], step.depends_on_step_ids
      assert_not_includes step.depends_on_step_ids, summarizer.id
    end
    assert_not_empty @s.members(@legacy)
    @s.members(@legacy).each { |step| assert_nil step.port_bindings }
    assert_not(@s.workflow.visible_steps.any? { |step| step.name == "Old wait" })

    @canvas.remove_edge("bind:#{@count}.title")
    assert_no_selector @canvas.edge_selector("bind:#{@count}.title")
    @canvas.save!
    assert_equal [ "notes" ], @s.members(@count).sole.port_bindings.keys
    assert_equal({ "context" => "period.day" }, @s.members(@summary).sole.port_bindings["text"])

    visit current_url
    @canvas.wait_until_ready
    assert_selector @canvas.edge_selector("bind:#{@summary}.text")
    assert_selector @canvas.edge_selector("bind:#{@count}.notes")
    assert_no_selector @canvas.edge_selector("bind:#{@count}.title")
    assert_no_selector @canvas.node_selector(@old_wait.id)

    @canvas.select_edge("bind:#{@count}.notes")
    assert_operator @canvas.edge_stroke_width("bind:#{@count}.notes"), :>, @canvas.edge_stroke_width("bind:#{@summary}.text")

    known = [ @draft, @summary, @count, @legacy ]
    added = -> { @s.workflow.reload.visible_steps.reject { |step| known.include?(step.composite.to_h["instance"]) } }
    @canvas.drop_wire_on_pane(@canvas.handle(@summary, :out, "summary"), offset: [ 400, 850 ])
    @canvas.pick_typed("Summarize text with an agent")
    @canvas.save!
    summarized = added.call.sole
    assert_equal({ "step" => summarizer.id, "file" => "summary.md" }, summarized.port_bindings.dig("text", "output"))
    known << summarized.composite["instance"]

    @canvas.press(@canvas.group("Count report"), :Enter)
    @canvas.press(find_button("Port menu of report on Count report"), :Enter)
    @canvas.press(find("[role='menuitem']", text: "New node from this port…"), :Enter)
    panel = @canvas.search_panel
    panel.assert_selector "[role='status']", text: /\A\d+ nodes? fits?\z/, wait: 15
    panel.assert_selector "[role='option'][aria-selected='true']", text: "Account brief before a call → notes"
    @canvas.press(panel.find("input[role='combobox']"), :Enter)
    within(find("[role='dialog']", text: "Connect inputs of Account brief before a call")) { @canvas.press(find_button("Insert", exact_text: true), :Enter) }
    assert_no_selector "[role='dialog']"
    page.document.synchronize { raise Capybara::ExpectationNotMet, "the new node covers the port it came from" if @canvas.handle(@count, :out, "report").obscured? }
    @canvas.save!
    reporter = @s.members(@count).sole
    assert_equal({ "step" => reporter.id, "file" => "report.md" }, added.call.sole.port_bindings.dig("notes", "output"))

    handle = @canvas.handle(@count, :in, "title")
    assert_equal "circle", handle["data-shape"]
    drawn, token = @canvas.port_colour(handle, "--app-port-text")
    assert_equal token, drawn

    mismatch = "bind:#{@count}.count"
    reporter.update_columns(port_bindings: reporter.port_bindings.merge("count" => { "output" => { "step" => summarizer.id, "file" => "summary.md" } }))
    visit current_url
    @canvas.wait_until_ready
    assert_selector "#{@canvas.edge_selector(mismatch)}[aria-label$='output type does not match']"
    @canvas.select_edge(mismatch)
    page.execute_script("arguments[0].focus()", find(@canvas.edge_selector(mismatch)))
    assert_selector "#{@canvas.edge_selector(mismatch)}:focus"
    drawn, token = @canvas.edge_colour(mismatch, "--app-danger-fg")
    assert_equal token, drawn

    @canvas.emulate!(color_scheme: "dark")
    assert_selector "html[data-mantine-color-scheme='dark']"
    @canvas.screenshot_canvas(Rails.root.join("tmp/screenshots/p15-2-ports-dark.png")) if ENV["CANVAS_SCREENSHOT"]
  end
end
