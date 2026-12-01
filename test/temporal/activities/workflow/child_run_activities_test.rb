# frozen_string_literal: true

require "test_helper"

module Activities
  module Workflow
    class ChildRunActivitiesTest < ActiveSupport::TestCase
      include TemporalActivityHelper

      setup do
        @company = create(:company)
        @user = create(:user, company: @company)
        @project = create(:project, company: @company, owner: @user)
        create(:agent_credential, user: @user, company: @company)
        inputs = [ { "name" => "client", "label" => "Client", "type" => "aixle/string@1", "required" => true } ]
        @body = create(:workflow, scope: @project, name: "Report", config: { "inputs" => inputs })
        write = create(:step, workflow: @body, name: "Write", position: 1, output_asset_specs: [ { "name" => "report.md" } ])
        @parent = create(:workflow, scope: @project, name: "Parent")
        config = { "workflow_id" => @body.id, "inputs" => { "client" => { "literal" => "Acme" } },
                   "collect" => [ { "step_key" => write.id.to_s, "output_name" => "report.md" } ] }
        node = with_feature(:workflow_action_steps, true, company: @company) do
          with_feature(:workflow_control_nodes, true, company: @company) do
            create(:step, workflow: @parent, name: "Run report", position: 1, kind: "run_workflow", agent: nil, kind_config: config)
          end
        end
        @run = WorkflowService.enqueue(workflow: @parent, project: @project, user: @user, source: :web)
        @node_run = @run.step_runs.find_by!(step_id: node.id)
        Rails.logger.stubs(:info)
        Rails.logger.stubs(:warn)
        Rails.logger.stubs(:error)
      end

      def started
        with_feature(:workflow_action_steps, true, company: @company) do
          with_feature(:workflow_control_nodes, true, company: @company) do
            run_activity(StartChildrenActivity, { "step_run_id" => @node_run.id })
          end
        end
      end

      test "start returns ids and words only" do
        result = started
        child = @node_run.child_runs.sole

        assert_equal({ "outcome" => nil, "max_parallel" => 1, "items" => [ { "index" => 0, "child_run_id" => child.id, "state" => "to_start" } ] }, result)
        assert_not_includes result.to_json, "Acme"
      end

      test "closed returns the two flags" do
        started
        child = @node_run.child_runs.sole

        result = run_activity(ChildClosedActivity, { "step_run_id" => @node_run.id, "child_run_id" => child.id })

        assert_equal({ "stop" => false, "cancelled" => false }, result)
      end

      test "cancel returns a count" do
        started
        @node_run.child_runs.sole.update_columns(state: "running")

        result = run_activity(CancelChildrenActivity, { "step_run_id" => @node_run.id, "reason" => "Run cancelled" })

        assert_equal({ "cancelled" => 1 }, result)
      end

      test "finish returns the outcome only" do
        started
        child = @node_run.child_runs.sole
        child.update_columns(state: "failed", failure_reason: "Acme is unhappy")

        result = run_activity(FinishChildrenActivity, { "step_run_id" => @node_run.id, "stopped" => nil })

        assert_equal({ "outcome" => "failed" }, result)
        assert_not_includes result.to_json, "Acme"
      end

      test "finish with a stop cancels" do
        started

        assert_equal({ "outcome" => "cancelled" }, run_activity(FinishChildrenActivity, { "step_run_id" => @node_run.id, "stopped" => "cancelled" }))
      end
    end
  end
end
