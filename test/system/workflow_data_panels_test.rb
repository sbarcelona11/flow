# frozen_string_literal: true

require "application_system_test_case"

class WorkflowDataPanelsTest < ApplicationSystemTestCase
  include BrowserConsole

  REGION = { "name" => "region", "label" => "Region", "type" => "aixle/string@1", "required" => true, "default" => "EU" }.freeze

  setup do
    @s = WorkflowCanvasScenario.new.build(inputs: [ REGION ], schedule: false)
    @secret = @s.add_secret(name: "API_TOKEN")
    @s.add_variable(name: "PLAIN_VAR")
    @s.add_secret_elsewhere(name: "OTHER_PROJECT_TOKEN")
    @s.add_step(name: "Collect notes", at: { "x" => 0, "y" => 0 })
    @s.insert_block(@s.stamp_lookup_block, at: { "x" => 840, "y" => 240 })
    sign_in_with_browser(@s.user)
  end

  test "data nodes, reviewers and allowed hosts are set in the browser and saved" do
    visit "/company/#{@s.company.slug}/projects/#{@s.project.id}/settings"
    fill_in "Hosts that may receive secrets", with: "api.example.com"
    click_button "Save Changes"
    assert_text "Saved"
    assert_equal [ "api.example.com" ], @s.project.reload.http_allowed_hosts

    canvas = WorkflowCanvasPage.new.open(@s)
    within(canvas.palette) { click_button "Transform data" }
    click_button "Add input"
    fill_in "Input name 1", with: "region"
    fill_in "Input value 1", with: "{{context:input.region}}"
    fill_in "Expression", with: "region"
    within("[aria-label='Result format']") { find("label", text: "Text", exact_text: true).click }

    within(canvas.palette) { click_button "Read a URL" }
    fill_in "URL", with: "https://api.example.com/items"
    click_button "Add header"
    fill_in "Header name 1", with: "Accept"
    fill_in "Header value 1", with: "application/json"
    canvas.pick("Secret", "API_TOKEN", absent: [ "PLAIN_VAR", "OTHER_PROJECT_TOKEN" ])
    fill_in "Secret header", with: "X-Api-Key"
    fill_in "Secret prefix", with: "Bearer "

    within(canvas.palette) { click_button "Approval", exact_text: true }
    canvas.pick("Who can decide", "Rita Reviewer")
    page.driver.browser.keyboard.type(:Escape)
    assert_no_selector "[role='option']"
    assert_field "Email them when the approval opens", checked: true
    uncheck "Email them when the approval opens", allow_label_click: true

    canvas.fit_view
    canvas.zoom_in_at(canvas.step_node("Read a URL"), 0.6)
    assert_selector ".react-flow__node", text: "GET api.example.com/items"
    assert_selector ".react-flow__node", text: "Transform data\nregion"
    find(".react-flow__node", text: "Read a URL").click
    assert_field "Secret header", with: "X-Api-Key"
    assert_field "Header name 1", with: "Accept"
    assert_field "Secret prefix", with: "Bearer "
    find(".react-flow__node", text: "Transform data").click
    assert_field "Expression", with: "region"
    assert_field "Input value 1", with: "{{context:input.region}}"

    within("[aria-label='Result format of Transform data']") { find("label", text: "JSON", exact_text: true).click }
    within("[aria-label='Result format']") { assert_selector "input[value='json']:checked", visible: :all }
    find(".react-flow__node", text: "Read a URL").click
    fill_in "Timeout (seconds) of Read a URL", with: "20"
    find(".react-flow__node", text: "Look up topic").click
    topic = find_field("Value for topic of Look up topic")
    topic.fill_in with: "renewals"
    topic.send_keys(:enter)

    canvas.save!(live: false)
    steps = @s.workflow.reload.visible_steps
    transform = steps.find { |s| s.kind_config.to_h["target"] == "transform" }.kind_config
    assert_equal [ "region", "json", { "region" => "{{context:input.region}}" } ],
                 transform.values_at("expression", "output_format", "arguments")
    lookup = steps.find { |s| s.kind_config.to_h["block"] == WorkflowCanvasScenario::LOOKUP_BLOCK }.kind_config
    assert_equal({ "topic" => "renewals" }, lookup["arguments"])
    http = steps.find { |s| s.kind_config.to_h["target"] == "http_request" }.kind_config
    assert_equal 20, http["timeout_seconds"]
    assert_equal "https://api.example.com/items", http.dig("arguments", "url")
    assert_equal({ "Accept" => "application/json" }, http.dig("arguments", "headers"))
    assert_equal [ @secret.id, "X-Api-Key", "Bearer " ], http.values_at("secret_id", "secret_header", "secret_prefix")
    approval = steps.find { |s| s.kind == "approval" }.kind_config
    assert_equal [ { "type" => "user", "id" => @s.reviewer.id } ], approval["reviewers"]
    assert_equal({ "notify" => false }, approval.slice("notify"))

    find(".react-flow__node", text: "Look up topic").click
    assert_field "Value for topic of Look up topic", with: "renewals"
    canvas.zoom_out_below(0.6)
    assert_no_field "Value for topic of Look up topic"
    assert_no_selector ".react-flow__node input, .react-flow__node textarea"
  end
end
