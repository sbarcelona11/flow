# frozen_string_literal: true

require "test_helper"

class BrowserConsoleTest < ActiveSupport::TestCase
  Message = Struct.new(:source, :text, :error) do
    def error? = error
  end

  class Host
    include BrowserConsole

    def initialize(messages) = @messages = messages

    private

    def browser_console_messages = @messages
  end

  test "an allowed message must match the message text exactly" do
    host = Host.new([ Message.new("console-api", "Failed to load resource: 500", true), Message.new("console-api", "Failed to load", true) ])

    assert_equal [ "console-api: Failed to load resource: 500" ], host.browser_errors(allow: [ "Failed to load" ])
  end

  test "an unlisted error is reported and a non-error is ignored" do
    host = Host.new([ Message.new("javascript", "boom", true), Message.new("console-api", "hello", false) ])

    assert_equal [ "javascript: boom" ], host.browser_errors(allow: [])
  end
end
