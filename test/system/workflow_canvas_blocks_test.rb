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
    assert_selector @canvas.group_selector("Draft with an agent")
    assert_equal 1, @canvas.groups("Draft with an agent").size
    assert_no_selector "[data-drop-active]"
    dropped = @canvas.group("Draft with an agent").rect
    assert_in_delta pane["x"] + 480, dropped["x"], 40
    assert_in_delta pane["y"] + 120, dropped["y"], 40
    draft = @canvas.instance_of("Draft with an agent")

    @canvas.drop_block("Summarize text with an agent", offset: [ 480, 420 ])
    within(find("[role='dialog']", text: "Connect inputs of Summarize text with an agent")) { click_button "Insert without connecting" }
    summary = @canvas.instance_of("Summarize text with an agent")
    @canvas.fit_view

    from = @canvas.handle(draft, :out, "draft")
    to = @canvas.handle(summary, :in, "text")
    assert_not from.obscured?, "the draft out handle is covered"
    assert_not to.obscured?, "the text in handle is covered"
    @canvas.drag_pointer(from, to)
    assert_selector @canvas.edge_selector("bind:#{summary}.text")
    assert_selector "[role='group'][aria-label='Input text, type aixle/string@1']"

    @canvas.move_node(@canvas.node(@notes.id), dx: 160, dy: 0)
    @canvas.save!

    producer = @s.members(draft).sole
    @s.members(summary).each do |step|
      assert_equal({ "step" => producer.id, "file" => "draft.md" }, step.port_bindings.dig("text", "output"))
    end
    notes = @s.workflow.reload.visible_steps.find { |step| step.name == "Collect notes" }
    assert_operator notes.canvas_position["x"], :>, 40

    visit current_url
    @canvas.wait_until_ready
    assert_selector @canvas.edge_selector("bind:#{summary}.text")
    assert_no_browser_errors
  end
end
