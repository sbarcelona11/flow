# frozen_string_literal: true

require "test_helper"

class Connectors::Transports::TransformContractTest < ActiveSupport::TestCase
  include Connectors::TransportContract

  setup do
    @project = create(:project, :standalone)
    @expression = "@"
  end

  def transport = @transport ||= Connectors::Registry.fetch(:transform).new
  def connection = @project
  def operation = transport.operations(@project).first
  def context = Connectors::Context.new(project: @project, user: nil, step_run_id: 1, run_id: 2, kind_config: { "expression" => @expression })
  def secret = "pxk_live_7Hq2ZtR9mWb4Nc8VxL1aPe6Ks3Dy5Fg0Ju"
  def backend_calls = @attempts.to_i
  def contract_arguments = { "rows" => [ 1, 2 ] }

  def invoke(outcome)
    result = super
    @attempts = @attempts.to_i + 1
    result
  end

  def stub_backend(outcome)
    case outcome
    when :success then @expression = "rows[?@ > `1`]"
    when :known_failure then @expression = "foo bar"
    else skip "n/a: a transform makes no call"
    end
  end

  test "it is registered for the transform target" do
    assert_equal Connectors::Transports::Transform, Connectors::Registry.for_target("transform")
  end

  test "a collection result is structured, anything else is text" do
    @expression = "rows"
    assert_equal [ 1, 2 ], transport.call(connection: @project, operation: operation, arguments: contract_arguments, context: context).structured

    @expression = "sum(rows)"
    result = transport.call(connection: @project, operation: operation, arguments: contract_arguments, context: context)
    assert_equal [ true, "3" ], [ result.ok?, result.text ]
  end
end
