# frozen_string_literal: true

require "test_helper"

class RunInputsClientCapTest < ActiveSupport::TestCase
  test "the form's 20-input cap is the server's" do
    source = Rails.root.join("app/frontend/shared/lib/runInputs.ts").read
    client = source[/export const MAX_RUN_INPUTS = (\d+);/, 1]

    assert_equal Workflows::RunInputs::MAX, client.to_i
  end
end
