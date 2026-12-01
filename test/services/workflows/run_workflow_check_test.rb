# frozen_string_literal: true

require "test_helper"

class Workflows::RunWorkflowCheckTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @actor = Versions::Actor.ui(@user)
  end

  def enabled(&)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company, &) }
  end

  def workflow(name, scope: @project) = create(:workflow, scope: scope, name: name)

  def runs(parent, body, name: "Run #{body.name}", depends_on: [], **config)
    step = nil
    enabled do
      Versions.save!(parent, actor: @actor) do
        step = parent.steps.create!(name: name, kind: "run_workflow", depends_on_step_ids: depends_on, kind_config: { "workflow_id" => body.id }.merge(config.stringify_keys))
      end
    end
    step
  end

  def stored_loop(step, body)
    Step.where(id: step.id).update_all(kind_config: { "workflow_id" => body.id, "for_each" => { "items" => { "context" => "input.list" } } })
  end

  def refusal(parent, body, **config)
    error = assert_raises(ActiveRecord::RecordInvalid) { runs(parent, body, **config) }
    error.record.errors.full_messages.to_sentence
  end

  test "a body must be an active workflow of the project" do
    parent = workflow("Parent")
    expected = "The workflow to run must be an active workflow of this project, not a draft."

    assert_includes refusal(parent, workflow("Elsewhere", scope: create(:project, company: @company, owner: @user))), expected
    archived = workflow("Archived")
    archived.update_columns(deleted_at: Time.current)
    assert_includes refusal(parent, archived), expected
    draft = workflow("Draft")
    draft.update_columns(draft_of_id: workflow("Original").id)
    assert_includes refusal(parent, draft), expected
    assert_includes refusal(parent, Struct.new(:id, :name).new(0, "Ghost")), expected

    assert_nothing_raised { runs(parent, workflow("Fine")) }
  end

  test "a workflow can't run itself" do
    parent = workflow("Parent")

    assert_includes refusal(parent, parent), "This workflow already runs #{parent.name}, so #{parent.name} can't run it."
  end

  test "a cycle is refused at save" do
    a = workflow("A")
    b = workflow("B")
    c = workflow("C")
    runs(a, b)

    assert_includes refusal(b, a), "This workflow already runs B, so B can't run it."

    runs(b, c)
    assert_includes refusal(c, a), "This workflow already runs C, so C can't run it."
  end

  test "depth three is refused" do
    a = workflow("A")
    b = workflow("B")
    c = workflow("C")
    d = workflow("D")
    runs(a, b)
    runs(b, c)
    message = "A workflow run by another one can run one more workflow, not a third level."

    assert_includes refusal(c, d), message
    assert_includes refusal(workflow("Top"), a), message
  end

  test "depth two is allowed in either order" do
    a = workflow("A")
    b = workflow("B")
    c = workflow("C")

    assert_nothing_raised do
      runs(b, c)
      runs(a, b)
    end
  end

  test "a loop inside a body is refused" do
    parent = workflow("Parent")
    body = workflow("Body")
    inner = workflow("Inner")
    message = "A workflow repeated for each item can't repeat another workflow itself."
    stored_loop(runs(body, inner), inner)

    assert_includes refusal(parent, body), message
  end

  test "a loop in a body's body is refused" do
    top = workflow("Top")
    middle = workflow("Middle")
    body = workflow("Body")
    inner = workflow("Inner")
    message = "A workflow repeated for each item can't repeat another workflow itself."
    runs(middle, body)
    stored_loop(runs(body, inner), inner)

    assert_includes refusal(top, middle), message
  end

  test "a loop is refused in a workflow that another one runs" do
    parent = workflow("Parent")
    body = workflow("Body")
    inner = workflow("Inner")
    runs(parent, body)
    step = runs(body, inner)
    stored_loop(step, inner)

    assert_includes Workflows::RunWorkflowCheck.errors(step.reload), "A workflow repeated for each item can't repeat another workflow itself."
  end

  test "a For each saved for real follows the same loop rules" do
    inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ]
    each = create(:workflow, scope: @project, name: "Per item", config: { "inputs" => inputs })
    loop_config = { for_each: { "items" => { "context" => "input.list" } } }
    parent = workflow("Parent")
    body = workflow("Body")
    runs(parent, body)

    assert_includes refusal(body, each, **loop_config), "A workflow repeated for each item can't repeat another workflow itself."
    assert_nothing_raised { runs(workflow("Alone"), each, **loop_config) }
    top = workflow("Top")
    nested = workflow("Nested")
    runs(nested, each, **loop_config)
    assert_includes refusal(top, nested), "A workflow repeated for each item can't repeat another workflow itself."
  end

  test "a loop in a workflow nobody runs is allowed" do
    body = workflow("Body")
    inner = workflow("Inner")
    step = runs(body, inner)
    stored_loop(step, inner)

    assert_empty Workflows::RunWorkflowCheck.errors(step.reload)
  end

  test "an input may read a step of this workflow only" do
    parent = workflow("Parent")
    body = create(:workflow, scope: @project, name: "Report", config: { "inputs" => [ { "name" => "client", "label" => "Client", "type" => "aixle/string@1", "required" => true } ] })
    other = create(:step, workflow: workflow("Elsewhere"), name: "Elsewhere")
    own = create(:step, workflow: parent, name: "Own", position: 1, output_asset_specs: [ { "name" => "x.txt" } ])
    binding = ->(step) { { "client" => { "output" => { "step" => step.id, "file" => "x.txt" } } } }

    assert_includes refusal(parent, body, inputs: binding.call(other)), "inputs read steps that are not in this workflow: #{other.id}"
    assert_nothing_raised { runs(parent, body, name: "Fine", depends_on: [ own.id ], inputs: binding.call(own)) }
  end

  test "an unset body is not an error at save" do
    parent = workflow("Parent")
    step = enabled { parent.steps.create!(name: "Run", kind: "run_workflow", kind_config: {}) }

    assert_empty Workflows::RunWorkflowCheck.errors(step)
    assert_nothing_raised { Workflows::RunWorkflowCheck.verify!(parent) }
    assert Workflows::RunWorkflowCheck.unset?(step)
  end

  test "verify! runs on every workflow write" do
    parent = workflow("Parent")
    body = workflow("Body")
    step = runs(parent, body)
    body.update_columns(deleted_at: Time.current)

    assert_raises(ActiveRecord::RecordInvalid) { Versions.save!(parent, actor: @actor) { step.update_columns(name: "Same") } }
  end
end
