# frozen_string_literal: true

require "application_system_test_case"

class WorkflowLogicNodesTest < ApplicationSystemTestCase
  include BrowserConsole

  setup do
    @s = WorkflowCanvasScenario.new.build(schedule: false, logic: true)
    @s.add_step(name: "Collect the numbers", at: { "x" => 0, "y" => 0 }, instructions: "Collect the weekly numbers",
                output_asset_specs: [ { "name" => "numbers.md", "asset_type" => "file", "required" => true } ])
    @body = create(:workflow, scope: @s.project, name: "Client report",
                              config: { "inputs" => [ { "name" => "client_name", "label" => "Client", "type" => "aixle/string@1", "required" => true } ] })
    @report = create(:step, workflow: @body, name: "Write the report", position: 1,
                            output_asset_specs: [ { "name" => "report.md", "asset_type" => "file", "required" => true } ])
    @linkedin = @s.add_step(name: "Post to LinkedIn", at: { "x" => 700, "y" => 0 }, instructions: "Post the digest to LinkedIn")
    @x = @s.add_step(name: "Post to X", at: { "x" => 700, "y" => 260 }, instructions: "Post the digest to X")
    sign_in_with_browser(@s.user)
  end

  test "a condition wires then and else, a Run a workflow node maps an input, and a For each sets its limits and lists its items" do
    canvas = WorkflowCanvasPage.new.open(@s)
    canvas.add_node("Condition")
    assert_text "Waits for Collect the numbers to complete before starting."
    fill_in "Condition", with: "`true`"
    canvas.fit_view
    assert_selector "[aria-label='Then branch of Condition']"
    assert_selector "[aria-label='Else branch of Condition']"

    canvas.connect_branch(from: "Condition", branch: "then", to: "Post to LinkedIn")
    canvas.connect_branch(from: "Condition", branch: "else", to: "Post to X")
    assert_equal "then", canvas.edge_label(from: "Condition", to: "Post to LinkedIn")
    assert_equal "else", canvas.edge_label(from: "Condition", to: "Post to X")
    canvas.save!(live: false)

    condition = @s.workflow.reload.visible_steps.find { |step| step.kind_config.to_h["target"] == "condition" }
    assert_equal({ condition.id.to_s => "then" }, @linkedin.reload.branch_dependencies)
    assert_equal({ condition.id.to_s => "else" }, @x.reload.branch_dependencies)

    visit current_url
    canvas.wait_until_ready
    assert_equal "else", canvas.edge_label(from: "Condition", to: "Post to X")

    run = create(:workflow_run, :completed, workflow: @s.workflow, project: @s.project, user: @s.user)
    create(:step_run, :completed, workflow_run: run, step: condition, branch_verdict: "then")
    create(:step_run, :completed, workflow_run: run, step: @linkedin)
    create(:step_run, :skipped, workflow_run: run, step: @x, skip_reason: "Branch not taken (Condition)")
    visit "/company/#{@s.company.slug}/projects/#{@s.project.id}/workflow_runs/#{run.id}"

    assert_text "Took then"
    click_button "Expand skipped session 2"
    assert_text "Branch not taken (Condition)"

    clients = @s.add_step(name: "List the clients", at: { "x" => 0, "y" => 260 }, position: 9, instructions: "List the weekly clients",
                          output_asset_specs: [ { "name" => "clients.json", "asset_type" => "file", "required" => true } ])
    card = create(:workflow, scope: @s.project, name: "Client card",
                             config: { "inputs" => [ { "name" => "item", "label" => "Client", "type" => "aixle/record@1", "required" => true } ] })
    create(:step, workflow: card, name: "Write the card", position: 1)

    canvas.open(@s)
    canvas.step_node("Collect the numbers").click
    canvas.add_node("Run a workflow")
    canvas.pick("Workflow to run", "Client report")
    assert_text "Effect: read (from Client report)"
    fill_in "Client value", with: "Acme"
    check "Write the report: report.md", allow_label_click: true
    canvas.save!(live: false)

    node = @s.workflow.reload.visible_steps.find { |step| step.kind == "run_workflow" }
    assert_equal({ "workflow_id" => @body.id, "inputs" => { "client_name" => { "literal" => "Acme" } },
                   "collect" => [ { "step_key" => @report.id.to_s, "output_name" => "report.md" } ], "output_name" => "run" },
                 node.kind_config)

    parent = create(:workflow_run, :running, workflow: @s.workflow, project: @s.project, user: @s.user)
    node_run = create(:step_run, :completed, workflow_run: parent, step: node)
    child = create(:workflow_run, :completed, workflow: @body, project: @s.project, user: @s.user,
                                              parent_step_run: node_run, root_run_id: parent.id, source: "parent_step")
    runs = "/company/#{@s.company.slug}/projects/#{@s.project.id}/workflow_runs"
    visit "#{runs}/#{parent.id}"
    click_link "Ran Client report"
    assert_current_path "#{runs}/#{child.id}"

    click_link "Started by Weekly digest (run ##{parent.id})"
    assert_current_path "#{runs}/#{parent.id}"

    canvas.open(@s)
    canvas.step_node("List the clients").click
    canvas.add_node("For each item")
    canvas.pick("Workflow to run", "Client card")
    canvas.pick("Items", "List the clients: clients.json")
    fill_in "Max items", with: "10"
    fill_in "Run at once", with: "2"
    assert_text(/Up to 10 items/)
    canvas.save!(live: false)

    loop_node = @s.workflow.reload.visible_steps.find { |step| step.kind_config.to_h.key?("for_each") }
    assert_equal "For each item", loop_node.name
    config = loop_node.kind_config
    assert_equal card.id, config["workflow_id"]
    assert_equal [ clients.id.to_s, "clients.json" ], config.dig("for_each", "items", "output").values_at("step", "file").map(&:to_s)
    assert_equal [ 10, 2, "continue" ], config["for_each"].values_at("max_items", "max_parallel", "on_item_failure")

    loop_run = create(:workflow_run, :running, workflow: @s.workflow, project: @s.project, user: @s.user)
    loop_step_run = create(:step_run, :running, workflow_run: loop_run, step: loop_node)
    names = %w[Acme Globex Initech]
    loop_step_run.update_columns(loop_items: names.each_with_index.map do |name, index|
      { "index" => index, "key" => name, "value" => { "name" => name }, "run_id" => nil, "reused_from" => nil, "body_fingerprint" => nil, "error" => nil }
    end)
    kids = %i[completed failed running].each_with_index.map do |state, index|
      create(:workflow_run, state, workflow: card, project: @s.project, user: @s.user, parent_step_run: loop_step_run,
                                   root_run_id: loop_run.id, source: "parent_step", item_index: index, item_key: names[index])
    end
    create(:step_run, workflow_run: kids.last, step: create(:step, workflow: card, name: "Approve the card", position: 2), state: "waiting_input")

    visit "#{runs}/#{loop_run.id}"
    assert_text "1 done · 1 failed · 1 waiting"
    assert_text "1 of 3 approvals waiting"
    click_link "Review item 3 (Initech)"
    assert_current_path "#{runs}/#{kids.last.id}"
    assert_link "Item 3 of 3 (Initech) of Weekly digest run ##{loop_run.id}"

    review_run = create(:workflow_run, :running, workflow: @s.workflow, project: @s.project, user: @s.user)
    review_step_run = create(:step_run, :running, workflow_run: review_run, step: loop_node)
    write_card = create(:step, workflow: card, name: "Write the card", position: 3)
    sign_off = create(:step, workflow: card, name: "Sign off the card", position: 4, kind: "approval", agent: nil, depends_on_step_ids: [ write_card.id ])
    review_step_run.update_columns(loop_items: names.each_with_index.map do |name, index|
      { "index" => index, "key" => name, "value" => { "name" => name }, "run_id" => nil, "reused_from" => nil, "body_fingerprint" => nil, "error" => nil }
    end)
    names.each_with_index do |name, index|
      child = create(:workflow_run, :running, workflow: card, project: @s.project, user: @s.user, parent_step_run: review_step_run,
                                              root_run_id: review_run.id, source: "parent_step", item_index: index, item_key: name)
      written = create(:step_run, workflow_run: child, step: write_card, state: "completed")
      create(:step_run, workflow_run: child, step: sign_off, state: "waiting_input")
      child.workflow_run_assets.create!(name: "card.md", produced_by_step_run: written, content_type: "text/markdown", file_size: 5,
                                        file: WorkflowRunAssetUploader.upload(StringIO.new("Card for #{name}"), :store))
    end
    TemporalService.stubs(:send_signal).returns({ ok: true })

    visit "#{runs}/#{review_run.id}"
    within "section[aria-label='Review approvals']" do
      assert_text "Card for Acme"
      assert_text "Card for Initech"
      assert_selector "input[type='checkbox']:checked", count: 3
      uncheck "Item 2 (Globex) · Sign off the card"
      click_button "Approve 2 selected"
    end
    assert_text "Approved 2 of 2."
    within "section[aria-label='Review approvals']" do
      assert_text "Card for Globex"
      assert_no_text "Card for Acme"
      assert_selector "input[type='checkbox']", count: 1
    end

    draft = @s.add_step(name: "Draft the card", at: { "x" => 0, "y" => 520 }, position: 30, instructions: "Draft the card for one client")
    @s.add_step(name: "Review the card", at: { "x" => 360, "y" => 520 }, position: 31, instructions: "Review the drafted card",
                 depends_on_step_ids: [ draft.id ])
    canvas.open(@s)
    canvas.step_node("Draft the card").click(:shift)
    canvas.step_node("Review the card").click(:shift)
    click_button "Make loop"
    dialog = find("[role='dialog']", text: "Make loop")
    within(dialog) do
      fill_in "Name", with: "Per client"
      find_field("Items").click
    end
    find("[role='option']", text: "List the clients: clients.json", exact_text: true).click
    within(dialog) do
      assert_text "each item of the list"
      click_button "Create loop"
    end

    canvas.wait_until_ready
    assert_selector "[aria-label^='For each item Per client']", wait: 15
    assert_equal 1, @s.workflow.reload.visible_steps.count { |step| step.name == "Per client" }
    assert_empty @s.workflow.visible_steps.select { |step| [ "Draft the card", "Review the card" ].include?(step.name) }
    assert_no_selector "ul[aria-label='Steps of the body']"

    click_button "Show the body of Per client"
    steps = find("ul[aria-label='Steps of the body']")
    assert_equal [ "Draft the card agent", "Review the card agent" ], steps.all("li").map { |item| item.text.gsub(/[\s,]+/, " ") }
    assert_selector "button[aria-expanded='true']", text: "Hide body"

    body = Workflow.find_by!(name: "#{@s.workflow.name} / Per client")
    click_link "Open body"
    assert_current_path "/company/#{@s.company.slug}/projects/#{@s.project.id}/workflows/#{body.id}/builder"
  end
end
