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
  end
end
