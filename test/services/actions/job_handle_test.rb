# frozen_string_literal: true

require "test_helper"

class Actions::JobHandleTest < ActiveSupport::TestCase
  test "integers and digit strings are tool results; the prefix is an action job" do
    assert_equal [ :tool_result, 42 ], Actions::JobHandle.decode(42)
    assert_equal [ :tool_result, 42 ], Actions::JobHandle.decode("42")
    assert_equal [ :action_job, 7 ], Actions::JobHandle.decode("action_job:7")
    assert_raises(ArgumentError) { Actions::JobHandle.decode("action_job:7;drop") }
  end

  test "anything else is refused" do
    [ nil, "", "abc", 1.5, "-1", "action_job:" ].each do |value|
      assert_raises(ArgumentError) { Actions::JobHandle.decode(value) }
    end
  end

  test "encode prefixes the job id" do
    assert_equal "action_job:9", Actions::JobHandle.encode(ActionJob.new(id: 9))
  end
end
