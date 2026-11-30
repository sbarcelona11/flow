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
        { from: "aixle/string@1", to: "aixle/string@1" },
        { from: "aixle/file@1", to: "aixle/string@1", file: "image.png" }
      ])

      assert_response :success
      verdicts = response.parsed_body["verdicts"]
      assert_equal [ true, false, true, false ], verdicts.pluck("ok")
      assert_equal "The record is passed as JSON text.", verdicts[0]["note"]
      assert_equal "This output is a file that isn't text (.md, .txt or .json), so it can't feed a text input.", verdicts[1]["reason"]
      assert_nil verdicts[2]["reason"]
      assert_equal verdicts[1]["reason"], verdicts[3]["reason"]
    end
  end

  test "json_argument answers as the save does: a whole JSON argument takes only what survives parsing" do
    with_feature(:workflow_action_steps, true, company: @company) do
      sign_in_as(@owner)
      port_check([
        { from: "aixle/record@1", to: "aixle/string@1", file: "rows.json", json_argument: true },
        { from: "aixle/record@1", to: "aixle/string@1", file: "rows.json" },
        { from: "aixle/file@1", to: "aixle/string@1", file: "rows.json", json_argument: true },
        { from: "aixle/integer@1", to: "aixle/number@1", file: "n.json", json_argument: true },
        { from: "aixle/record@1", to: "aixle/string@1", file: "rows.md", json_argument: true }
      ])

      assert_response :success
      verdicts = response.parsed_body["verdicts"]
      assert_equal [ false, true, false, true, true ], verdicts.pluck("ok")
      assert_match(/read as data when the step runs/, verdicts[0]["reason"])
    end
  end

  test "json_argument must be a boolean" do
    with_feature(:workflow_action_steps, true, company: @company) do
      sign_in_as(@owner)
      port_check([ { from: "aixle/string@1", to: "aixle/string@1", json_argument: "yes" } ])

      assert_response :unprocessable_content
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

  test "accepts exactly 50 pairs" do
    with_feature(:workflow_action_steps, true, company: @company) do
      sign_in_as(@owner)
      port_check(Array.new(50) { { from: "aixle/string@1", to: "aixle/string@1" } })
      assert_response :success
      assert_equal 50, response.parsed_body["verdicts"].size
    end
  end

  test "a null byte in the file name is refused with a 422" do
    with_feature(:workflow_action_steps, true, company: @company) do
      sign_in_as(@owner)
      port_check([ { from: "aixle/file@1", to: "aixle/record@1", file: "a\u0000.md" } ])
      assert_response :unprocessable_content
      assert_match(/Pair 1/, response.parsed_body["error"])
    end
  end

  test "a non-hash pair is refused naming its position" do
    with_feature(:workflow_action_steps, true, company: @company) do
      sign_in_as(@owner)
      port_check([ { from: "aixle/string@1", to: "aixle/string@1" }, "oops" ])
      assert_response :unprocessable_content
      assert_match(/Pair 2/, response.parsed_body["error"])
    end
  end

  test "non-text values are refused" do
    with_feature(:workflow_action_steps, true, company: @company) do
      sign_in_as(@owner)
      port_check([ { from: { a: 1 }, to: "aixle/string@1" } ])
      assert_response :unprocessable_content
    end
  end

  test "pairs that is not a list is refused" do
    with_feature(:workflow_action_steps, true, company: @company) do
      sign_in_as(@owner)
      post port_check_api_v1_project_blocks_path(@project), params: { pairs: "x" }, as: :json
      assert_response :unprocessable_content
      post port_check_api_v1_project_blocks_path(@project), params: { pairs: { from: "a" } }, as: :json
      assert_response :unprocessable_content
    end
  end

  test "an over-long ref is refused" do
    with_feature(:workflow_action_steps, true, company: @company) do
      sign_in_as(@owner)
      port_check([ { from: "x" * 300, to: "aixle/string@1" } ])
      assert_response :unprocessable_content
    end
  end

  test "an unknown to is refused with a reason" do
    with_feature(:workflow_action_steps, true, company: @company) do
      sign_in_as(@owner)
      port_check([ { from: "aixle/string@1", to: "nonsense" } ])
      assert_equal "Unknown type nonsense.", response.parsed_body["verdicts"].first["reason"]
    end
  end
end
