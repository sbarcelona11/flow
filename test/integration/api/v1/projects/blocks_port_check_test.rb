# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::BlocksPortCheckTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
  end

  teardown { teardown_authz }

  def port_check(pairs) = post(port_check_api_v1_project_blocks_path(@project), params: { pairs: pairs }, as: :json)

  test "answers each pair in order" do
    with_feature(:workflow_action_steps, true, company: @company) do
      sign_in_as(@owner)
      port_check([
        { from: "aixle/record@1", to: "aixle/string@1" },
        { from: "aixle/file@1", to: "aixle/string@1", file: "x.png" },
        { from: "aixle/string@1", to: "aixle/string@1" }
      ])

      assert_response :success
      verdicts = response.parsed_body["verdicts"]
      assert_equal [ true, false, true ], verdicts.pluck("ok")
      assert_equal "The record is passed as JSON text.", verdicts[0]["note"]
      assert_equal "This output is a file that isn't text (.md or .txt), so it can't feed a text input.", verdicts[1]["reason"]
      assert_nil verdicts[2]["reason"]
    end
  end

  test "refuses more than 50 pairs" do
    with_feature(:workflow_action_steps, true, company: @company) do
      sign_in_as(@owner)
      port_check(Array.new(51) { { from: "aixle/string@1", to: "aixle/string@1" } })
      assert_response :unprocessable_content
    end
  end

  test "refuses no pairs" do
    with_feature(:workflow_action_steps, true, company: @company) do
      sign_in_as(@owner)
      port_check([])
      assert_response :unprocessable_content
    end
  end

  test "unknown type ref is refused with a reason" do
    with_feature(:workflow_action_steps, true, company: @company) do
      sign_in_as(@owner)
      port_check([ { from: "nonsense", to: "aixle/string@1" } ])
      assert_response :success
      verdict = response.parsed_body["verdicts"].first
      refute verdict["ok"]
      assert_equal "Unknown type nonsense.", verdict["reason"]
    end
  end

  test "needs workflow_action_steps" do
    with_feature(:workflow_action_steps, false, company: @company) do
      sign_in_as(@owner)
      port_check([ { from: "aixle/string@1", to: "aixle/string@1" } ])
      assert_response :not_found
    end
  end

  test "is a project write" do
    with_feature(:workflow_action_steps, true, company: @company) do
      assert_project_write(transport: :api) do
        post port_check_api_v1_project_blocks_path(@project), params: { pairs: [ { from: "aixle/string@1", to: "aixle/string@1" } ] }, as: :json
      end
    end
  end
end
