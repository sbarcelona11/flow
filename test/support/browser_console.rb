# frozen_string_literal: true

# Fails a system test on any browser error: a console.error, an error-level log entry or an uncaught
# exception. Include it in the test class; the check runs in teardown (test/lib/system_test_console_gate_test.rb
# fails a builder system test that does not).
module BrowserConsole
  # Exact message texts that may appear. Every entry names the finding (F<n>) that allows it.
  ALLOWED = [].freeze

  def teardown
    dump_browser_console if failed?
    assert_no_browser_errors
  ensure
    super
  end

  def clear_browser_console
    page.driver.browser.console.clear
  end

  def browser_errors(allow: ALLOWED)
    browser_console_messages.select(&:error?).reject { |m| allow.include?(m.text) }.map { |m| "#{m.source}: #{m.text}" }
  end

  def assert_no_browser_errors(allow: ALLOWED)
    errors = browser_errors(allow: allow)
    take_screenshot if errors.any?
    assert_empty errors, "Browser errors:\n#{errors.join("\n")}"
  end

  private

  # Ferrum's console, not `js_errors: true`: that one raises on the main thread at a time of its own
  # choosing (ferrum page.rb:615-619), so it cannot be asserted at a known point or cleared.
  def browser_console_messages
    page.driver.browser.console.to_a
  end

  def dump_browser_console
    browser_console_messages.each { |m| $stdout.puts("[browser #{m.type}] #{m.source}: #{m.text}") }
  end
end
