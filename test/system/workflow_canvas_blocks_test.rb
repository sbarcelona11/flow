# frozen_string_literal: true

require "application_system_test_case"

class WorkflowCanvasBlocksTest < ApplicationSystemTestCase
  include BrowserConsole

  setup do
    @s = WorkflowCanvasScenario.new.build
    @notes = @s.add_step(name: "Collect notes", at: { "x" => 0, "y" => 0 })
    sign_in_with_browser(@s.user)
    @canvas = WorkflowCanvasPage.new.open(@s)
    assert page.evaluate_script("matchMedia('(prefers-reduced-motion: reduce)').matches")
  end

  test "the canvas opens cleanly, takes dropped blocks and saves a port-to-port connection" do
    within(@canvas.node("start")) do
      assert_text "Schedule"
      assert_text "When the schedule fired"
    end
    assert_selector "[data-testid='rf__node-#{@notes.id}']"
    within(@canvas.palette) do
      %w[Session Approval Wait Action].each { |kind| assert_button kind, exact_text: true }
      assert_button "Transform data"
      assert_button "Read a URL"
      click_button "Aixle"
      assert_button "Draft with an agent"
    end

    assert_no_browser_errors
    page.execute_script("console.error('harness probe')")
    page.execute_script("setTimeout(() => { throw new Error('harness throw') })")
    page.document.synchronize(3) { raise Capybara::ExpectationNotMet if browser_errors.size < 2 }
    assert(browser_errors.any? { |e| e.include?("harness probe") })
    assert(browser_errors.any? { |e| e.include?("harness throw") })
    clear_browser_console

    pane = @canvas.pane_rect
    assert_operator pane["height"], :>=, 560

    @canvas.drop_block("Draft with an agent", offset: [ 480, 120 ])
    within(find("[role='dialog']", text: "Connect inputs of Draft with an agent")) do
      assert_not find_button("Insert", exact_text: true).obscured?
      click_button "Insert without connecting"
    end
    assert_selector @canvas.group_selector("Draft with an agent"), count: 1
    assert_no_selector "[data-drop-active]"
    dropped = @canvas.group("Draft with an agent").rect
    assert_in_delta pane["x"] + 480, dropped["x"], 40
    assert_in_delta pane["y"] + 120, dropped["y"], 40
    draft = @canvas.instance_of("Draft with an agent")

    @canvas.drop_block("Summarize text with an agent", offset: [ 480, 420 ])
    within(find("[role='dialog']", text: "Connect inputs of Summarize text with an agent")) { click_button "Insert without connecting" }
    assert_selector @canvas.group_selector("Summarize text with an agent"), count: 1
    summary = @canvas.instance_of("Summarize text with an agent")
    dropped = @canvas.group("Summarize text with an agent").rect
    assert_in_delta pane["x"] + 480, dropped["x"], 40
    assert_in_delta pane["y"] + 420, dropped["y"], 40
    @canvas.fit_view

    from = @canvas.handle(draft, :out, "draft")
    to = @canvas.handle(summary, :in, "text")
    assert_not from.obscured?, "the draft out handle is covered"
    assert_not to.obscured?, "the text in handle is covered"
    assert_no_selector "[data-testid^='rf__edge-bind:']"
    @canvas.drag_pointer(from, @canvas.pane_point)
    @canvas.search_panel.assert_text "Connect from Draft with an agent"
    page.driver.browser.keyboard.type(:Escape)
    assert_no_selector "input[role='combobox'][aria-label='Search nodes']"
    assert_no_selector "[data-testid^='rf__edge-bind:']"
    assert_no_browser_errors
    @canvas.drag_pointer(from, to)
    assert_selector @canvas.edge_selector("bind:#{summary}.text"), count: 1
    assert_selector "[role='group'][aria-label='Input text, type aixle/string@1']"

    assert_selector @canvas.group_selector("Draft with an agent"), count: 1
    assert_selector @canvas.group_selector("Summarize text with an agent"), count: 1
    notes_node = @canvas.node(@notes.id)
    before_x = notes_node.rect["x"]
    seeded_x = @notes.reload.canvas_position["x"]
    @canvas.move_node(notes_node, dx: 160, dy: 0)
    moved = notes_node.rect["x"] - before_x
    assert_in_delta 160, moved, 25
    zoom = @canvas.zoom
    @canvas.save!

    producer = @s.members(draft).sole
    assert_not_empty @s.members(summary)
    @s.members(summary).each do |step|
      assert_equal %w[text], step.port_bindings.keys
      assert_equal({ "step" => producer.id, "file" => "draft.md" }, step.port_bindings.dig("text", "output"))
    end
    notes = @s.workflow.reload.visible_steps.find { |step| step.name == "Collect notes" }
    assert_in_delta seeded_x + (moved / zoom), notes.canvas_position["x"], 3

    visit current_url
    @canvas.wait_until_ready
    assert_selector @canvas.edge_selector("bind:#{summary}.text"), count: 1
    assert_in_delta seeded_x + (moved / zoom), @notes.reload.canvas_position["x"], 3
    assert_no_browser_errors

    x, y = @canvas.open_search_by_double_click
    @canvas.search_and_pick("transform", origin: "Aixle")
    transform = @canvas.step_node("Transform data")
    assert_in_delta x, transform.rect["x"], 40
    assert_in_delta y, transform.rect["y"], 40
    fill_in "Expression", with: "items"

    @canvas.press(transform, "/")
    within(@canvas.search_panel) do
      within(:xpath, ".//*[@role='group'][./*[normalize-space(.)='Recent']]") do
        assert_selector "[role='option'][aria-selected='true']", text: "Transform data"
      end
      find("input[role='combobox']").send_keys(:enter)
    end
    assert_selector ".react-flow__node-step", text: "Transform data", count: 2
    fill_in "Expression", with: "items"

    find("label", text: "List", exact_text: true).click
    click_button "Add node"
    @canvas.search_and_pick("Read a URL")
    fill_in "URL", with: "https://api.example.com/items"
    @canvas.save!

    added = @s.workflow.reload.visible_steps
    assert_equal 2, added.count { |step| step.name == "Transform data" && step.kind_config["target"] == "transform" }
    read = added.find { |step| step.name == "Read a URL" }
    assert_equal "https://api.example.com/items", read.kind_config.dig("arguments", "url")
    assert_no_browser_errors
  end
end
