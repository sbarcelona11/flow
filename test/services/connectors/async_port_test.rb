# frozen_string_literal: true

require "test_helper"

class Connectors::AsyncPortTest < ActiveSupport::TestCase
  test "a transport is synchronous unless it says otherwise" do
    transport = Class.new(Connectors::Transport).new

    assert_not transport.async?
    assert_raises(RuntimeError) { transport.status({}) }
  end

  test "an asynchronous transport without status or finish raises NotImplementedError" do
    transport = Class.new(Connectors::Transport) { def async? = true }.new

    assert_raises(NotImplementedError) { transport.status({}) }
    assert_raises(NotImplementedError) { transport.finish({}) }
  end

  test "the catalog lists MCP, then Wrapper, then REST targets" do
    project = create(:project, :standalone)
    create(:mcp_server, :with_tool_schemas, scope: project, snapshot_tools: [ { "name" => "search" } ])
    create(:tool, scope: project)
    create(:api_operation, api_connector: create(:api_connector, scope: project))

    assert_equal %w[mcp_tool wrapper rest_operation], Actions::Catalog.new(project).targets.map(&:type)
  end

  test "async_for? follows async? unless a transport overrides it" do
    assert_equal false, Class.new(Connectors::Transport).new.async_for?(:any) # rubocop:disable Minitest/RefuteFalse
    assert Class.new(Connectors::Transport) { def async? = true }.new.async_for?(:any)
    assert_equal false, Connectors::Transports::Wrapper.new.uses_action_jobs? # rubocop:disable Minitest/RefuteFalse
  end

  test "the port has no job deadline or rate limit by default" do
    transport = Class.new(Connectors::Transport).new
    assert_nil transport.job_deadline_seconds(:any)
    assert_nil transport.rate_limit(:any)
  end

  test "job status and file result carry their defaults" do
    status = Connectors::JobStatus.new(state: "running")
    assert_equal [ nil, nil, false, nil ], [ status.error, status.result, status.transient, status.reported_cost_cents ]
    assert_equal %w[running done failed], Connectors::JobStatus::STATES
    assert_nil Connectors::Result.new.file
    assert_nil Connectors::Context.new(project: nil, user: nil, step_run_id: 1, run_id: 2).idempotency_key
  end
end
