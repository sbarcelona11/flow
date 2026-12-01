# frozen_string_literal: true

require "test_helper"

class Nodes::ContractCoverageTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
    @company = @project.company
    @workflow = create(:workflow, scope: @project)
  end

  Nodes::Contract::DATA_TARGETS.each do |target|
    test "#{target} is a registered, read-only action target whose default config saves" do
      with_feature(:workflow_action_steps, true, company: @company) do
        with_feature(:workflow_control_nodes, true, company: @company) do
        node = Nodes::Contract.for_project(@project).find { |n| n.id == "action:#{target}" }
        assert_includes Step::ACTION_TARGETS, target
        assert_includes Connectors::Registry.targets, target
        arguments = target == "http_request" ? { "url" => "https://api.example.com/" } : { "rows" => "[]" }
        config = { "target" => target, "effect" => "write", "arguments" => arguments }
        config["expression"] = target == "condition" ? "length(rows) > `0`" : "rows" if %w[transform condition].include?(target)
        step = create(:step, workflow: @workflow, kind: "action", agent: nil, kind_config: config)

        assert_equal "read", step.kind_config["effect"]
        assert_equal node.effect, step.kind_config["effect"]
        end
      end
    end
  end

  test "every step kind is described and approval settings name reviewers" do
    ids = Nodes::Contract.for_project(@project).map(&:id)
    assert_equal Step::KINDS.map { |kind| "step:#{kind}" } + [ "step:for_each" ], ids.grep(/\Astep:/)
    approval = Nodes::Contract.for_project(@project).find { |node| node.id == "step:approval" }
    assert_includes approval.settings["properties"].keys, "reviewers"
  end

  test "a workflow chaining transform, read a URL, a named approval and run inputs saves and starts like a form run" do
    with_feature(:workflow_action_steps, true, company: @company) do
      user = @project.owner
      create(:agent_credential, user: user, company: @company)
      inputs = [ { "name" => "region", "label" => "Region", "type" => "aixle/string@1", "required" => true, "default" => "EU" } ]
      workflow = create(:workflow, scope: @project, config: { "inputs" => inputs })
      shape = create(:step, workflow: workflow, position: 1, kind: "action", agent: nil, name: "Shape",
                            kind_config: { "target" => "transform", "expression" => "{region: region}",
                                           "arguments" => { "region" => "{{context:input.region}}" } })
      fetch = create(:step, workflow: workflow, position: 2, kind: "action", agent: nil, name: "Fetch",
                            kind_config: { "target" => "http_request", "output_name" => "response.json",
                                           "arguments" => { "url" => "https://api.example.com/v1/items",
                                                            "query" => { "region" => "{{context:input.region}}" } } })
      approval = create(:step, workflow: workflow, position: 3, kind: "approval", agent: nil,
                               kind_config: { "timeout_seconds" => 3600, "reviewers" => [ { "type" => "user", "id" => user.id } ] })

      assert_equal %w[transform http_request], [ shape, fetch ].map { |s| s.kind_config["target"] }
      assert_equal [ { "type" => "user", "id" => user.id } ], approval.kind_config["reviewers"]
      assert_nothing_raised { Versions.verify!(workflow.reload) }
      assert_empty DataFlow::Check.for_workflow(workflow, project: @project).issues.select { |issue| issue.severity.to_s == "error" }

      TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)
      run = WorkflowService.enqueue(workflow: workflow, project: @project, user: user, source: :web, inputs: { "region" => "US" })

      assert_predicate run, :persisted?
      assert_equal({ "region" => "US" }, run.shared_context["input"])
    end
  end
end
