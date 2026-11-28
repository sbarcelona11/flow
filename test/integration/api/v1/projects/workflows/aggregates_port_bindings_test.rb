# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::Workflows::AggregatesPortBindingsTest < ActionDispatch::IntegrationTest
  INSTANCE = "3f0a9c1e-5b7d-4e21-9a64-0c8d2b1f7a55"
  BINDINGS = { "notes" => { "output" => { "step" => "new-1", "file" => "summary.md" }, "creates_dependency" => true } }.freeze

  setup do
    company = create(:company)
    owner = create(:user, :admin, :onboarding_completed, company: company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: company, owner: owner)
    @workflow = create(:workflow, scope: @project, name: "Report")
    sign_in_as(owner)
  end

  def save(steps)
    put api_v1_project_workflow_aggregate_path(@project, @workflow),
        params: { base_version: @workflow.reload.current_version_number, aggregate: { name: "Report", steps: steps } }, as: :json
  end

  def composite(node) = { ref: "acme/report@1", instance: INSTANCE, node: node }

  def members(first_map, second_map)
    [
      { key: "new-1", name: "Produce", output_asset_specs: [ { name: "summary.md" } ] },
      { key: "new-2", name: "Draft", composite: composite("draft"), port_bindings: first_map, depends_on_step_ids: [ "new-1" ] },
      { key: "new-3", name: "Review", composite: composite("review"), port_bindings: second_map, depends_on_step_ids: [ "new-2" ] }
    ]
  end

  test "a new instance's map saves on every member, with draft keys rewritten to ids" do
    save(members(BINDINGS, BINDINGS))

    assert_response :success
    producer = @workflow.steps.not_deleted.find_by!(name: "Produce")
    %w[Draft Review].each do |name|
      assert_equal({ "notes" => { "output" => { "step" => producer.id, "file" => "summary.md" }, "creates_dependency" => true } },
                   @workflow.steps.not_deleted.find_by!(name: name).port_bindings)
    end
    draft = response.parsed_body["steps"].find { |s| s["name"] == "Draft" }
    assert draft["portBindings"]["notes"]["creates_dependency"]
    assert_equal producer.id, draft["portBindings"]["notes"]["output"]["step"]
    assert_nil response.parsed_body["steps"].find { |s| s["name"] == "Produce" }["portBindings"]
  end

  test "an empty map is kept as an empty map" do
    save(members({}, {}))

    assert_response :success
    assert_equal({}, @workflow.steps.not_deleted.find_by!(name: "Draft").port_bindings)
  end

  test "instance steps with different maps are refused" do
    save(members(BINDINGS, {}))

    assert_response :unprocessable_entity
    assert_match(/share the same port bindings/, response.body)
    assert_empty @workflow.steps.not_deleted

    save(members(BINDINGS, nil))

    assert_response :unprocessable_entity
    assert_match(/share the same port bindings/, response.body)
  end

  test "a binding to a step that is not in the payload is refused" do
    bad = { "notes" => { "output" => { "step" => "new-9", "file" => "summary.md" } } }
    save(members(bad, bad))

    assert_response :unprocessable_entity
    assert_match(/binds a port to a step that is not in the workflow/, response.body)
  end

  test "a save with only existing step refs stores integer refs" do
    producer = create(:step, workflow: @workflow, name: "Produce", position: 1)
    spec = { id: producer.id, name: "Produce" }
    bound = { "notes" => { "output" => { "step" => producer.id.to_s, "file" => "summary.md" } } }
    save([ spec, { key: "new-2", name: "Draft", composite: composite("draft"), port_bindings: bound, depends_on_step_ids: [ producer.id ] } ])

    assert_response :success
    assert_equal producer.id, @workflow.steps.not_deleted.find_by!(name: "Draft").port_bindings.dig("notes", "output", "step")
  end

  test "the single-step API refuses an output of a step in another project" do
    foreign = create(:step, workflow: create(:workflow, scope: create(:project, company: @project.company, owner: @project.owner)))
    bound = { "notes" => { "output" => { "step" => foreign.id, "file" => "summary.md" } } }
    post api_v1_project_workflow_steps_path(@project, @workflow),
         params: { base_version: @workflow.reload.current_version_number, step: { name: "Draft", port_bindings: bound } }, as: :json

    assert_response :unprocessable_entity
    assert_match(/not in this workflow/, response.body)
  end

  test "a malformed map is refused" do
    bad = { "notes" => { "literal" => 5 } }
    save(members(bad, bad))

    assert_response :unprocessable_entity
  end

  test "a save that ungroups an instance writes the ports into the step and sub-step text" do
    map = { "audience" => { "literal" => "the leadership team" } }
    step = create(:step, workflow: @workflow, name: "Draft", position: 1, instructions: "For {{port:audience}}",
                         composite: composite("draft"), port_bindings: map)
    sub = step.sub_steps.create!(name: "Check", instructions: "Check {{port:audience}}", position: 1)

    save([ { id: step.id, name: "Draft", instructions: "For {{port:audience}}", composite: nil, port_bindings: nil,
             sub_steps: [ { id: sub.id, name: "Check", instructions: "Check {{port:audience}}", position: 1 } ] } ])

    assert_response :success
    assert_equal "For the leadership team", step.reload.instructions
    assert_nil step.port_bindings
    assert_equal "Check the leadership team", sub.reload.instructions
  end

  test "a save that ungroups an instance is refused while agent text reads a context binding" do
    step = create(:step, workflow: @workflow, name: "Draft", position: 1, instructions: "Week {{port:week}}",
                         composite: composite("draft"), port_bindings: { "week" => { "context" => "period.week_start" } })

    save([ { id: step.id, name: "Draft", instructions: "Week {{port:week}}", composite: nil, port_bindings: nil } ])

    assert_response :unprocessable_entity
    assert_match(/period\.week_start/, response.body)
    assert_equal "Week {{port:week}}", step.reload.instructions
  end

  test "the step API clearing composite writes the ports into the text" do
    step = create(:step, workflow: @workflow, name: "Draft", position: 1, instructions: "For {{port:audience}}",
                         composite: composite("draft"), port_bindings: { "audience" => { "literal" => "ops" } })

    put api_v1_project_workflow_step_path(@project, @workflow, step),
        params: { base_version: @workflow.reload.current_version_number, step: { composite: nil } }, as: :json

    assert_response :success
    assert_equal "For ops", step.reload.instructions
    assert_nil step.port_bindings
  end

  test "ungrouping while the text names a step created in the same save keeps the written ports" do
    step = create(:step, workflow: @workflow, name: "Draft", position: 1, instructions: "For {{port:audience}}",
                         composite: composite("draft"), port_bindings: { "audience" => { "literal" => "ops" } })
    text = "For {{port:audience}} with {{output:new-2:x.md}}"

    save([ { id: step.id, name: "Draft", instructions: text, composite: nil, port_bindings: nil, depends_on_step_ids: [ "new-2" ] },
           { key: "new-2", name: "Make", output_asset_specs: [ { name: "x.md" } ] } ])

    assert_response :success
    made = @workflow.steps.not_deleted.find_by!(name: "Make")
    assert_equal "For ops with {{output:#{made.id}:x.md}}", step.reload.instructions
  end

  test "the step API and an aggregate save that null the map of a kept block write the ports into the text" do
    map = { "audience" => { "literal" => "ops" } }
    one = create(:step, workflow: @workflow, name: "One", position: 1, instructions: "For {{port:audience}}", composite: composite("a"), port_bindings: map)
    two = create(:step, workflow: @workflow, name: "Two", position: 2, instructions: "Again {{port:audience}}", composite: composite("b").merge(instance: SecureRandom.uuid), port_bindings: map)

    put api_v1_project_workflow_step_path(@project, @workflow, one),
        params: { base_version: @workflow.reload.current_version_number, step: { port_bindings: nil } }, as: :json
    assert_response :success
    assert_equal "For ops", one.reload.instructions

    save([ { id: one.id, name: "One", instructions: "For ops", composite: composite("a"), port_bindings: nil },
           { id: two.id, name: "Two", instructions: "Again {{port:audience}}", composite: two.composite, port_bindings: nil } ])
    assert_response :success
    assert_equal "Again ops", two.reload.instructions
  end

  test "ungrouping is accepted when the same save removes the sub-step that read a context port" do
    step = create(:step, workflow: @workflow, name: "Draft", position: 1, instructions: "For {{port:audience}}",
                         composite: composite("draft"), port_bindings: { "audience" => { "literal" => "ops" }, "week" => { "context" => "period.week_start" } })
    sub = step.sub_steps.create!(name: "Check", instructions: "Week {{port:week}}", position: 1)

    save([ { id: step.id, name: "Draft", instructions: "For {{port:audience}}", composite: nil, port_bindings: nil, sub_steps: [] } ])

    assert_response :success
    assert_equal "For ops", step.reload.instructions
    assert sub.reload.deleted?
  end

  test "ungrouping is still refused when the save keeps the sub-step that reads a context port" do
    again = create(:step, workflow: @workflow, name: "Again", position: 1, instructions: "x", composite: composite("again"),
                          port_bindings: { "week" => { "context" => "period.week_start" } })
    kept = again.sub_steps.create!(name: "Check", instructions: "Week {{port:week}}", position: 1)
    save([ { id: again.id, name: "Again", instructions: "x", composite: nil, port_bindings: nil,
             sub_steps: [ { id: kept.id, name: "Check", instructions: "Week {{port:week}}", position: 1 } ] } ])
    assert_response :unprocessable_entity
  end
end
