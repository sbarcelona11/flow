# frozen_string_literal: true

require "test_helper"

# The browser-error gate is opt-in per class, so a new builder test that forgets it would pass with errors.
class SystemTestConsoleGateTest < ActiveSupport::TestCase
  FILES = Dir[Rails.root.join("test/system/*_test.rb")].freeze

  test "every system test that opens the workflow builder includes BrowserConsole" do
    builder = FILES.select { |f| File.read(f).match?(%r{WorkflowCanvasPage|/builder\b}) }

    assert_not_empty builder
    assert_empty builder.reject { |f| File.read(f).match?(/^\s*include BrowserConsole$/) }.map { |f| File.basename(f) }
  end

  test "no system test replaces BrowserConsole's teardown" do
    assert_empty FILES.select { |f| File.read(f).match?(/^\s*def teardown\b/) }.map { |f| File.basename(f) }
  end
end
