# frozen_string_literal: true

require "test_helper"

module Demo
  class PilotWorkflowsTest < ActiveSupport::TestCase
    PILOTS = {
      "Monthly Report (demo)" => %w[report.md],
      "AI visibility snapshot (demo)" => %w[snapshot.md],
      "Social Content Pipeline (demo)" => %w[linkedin-post.md image-brief.md publishing-pack.md],
      "Use Case Pipeline (demo)" => %w[use-cases.md gallery.html]
    }.freeze

    setup do
      @project = create(:project, :standalone)
    end

    test "loads the four pilots as saved workflows that pass every check a run makes" do
      workflows = PilotWorkflows.new(@project).call

      assert_equal PILOTS.keys, workflows.map(&:name)
      workflows.each do |workflow|
        steps = workflow.steps.not_deleted.to_a

        assert_equal 1, workflow.current_version_number, workflow.name
        assert_equal @project, workflow.scope
        assert_empty DataFlow::Check.for_workflow(workflow, project: @project).issues.map(&:message), workflow.name
        assert_nil Approvals::RevisionRule.verify!(workflow)
        assert_nil Actions::Governance.verify!(workflow)
        assert_equal [], steps.select(&:action?).map(&:name)
        assert steps.select(&:kind_agent?).all? { |step| step.agent_id.nil? && step.tool_ids.empty? && step.allow_non_interactive }
        outputs = steps.flat_map { |step| step.output_specs.map(&:name) }
        assert_empty PILOTS.fetch(workflow.name) - outputs, workflow.name
      end
    end

    test "each pilot has a review its reviewer can edit and send back for another version" do
      PilotWorkflows.new(@project).call.each do |workflow|
        review = workflow.steps.not_deleted.find { |step| step.kind_approval? && step.approval_max_revisions.positive? }

        assert review, "#{workflow.name} has no revising review"
        assert review.approval_allow_edit?
        producer = review.approval_producer_step
        assert_equal "never", producer.skip_policy
      end
    end

    test "the sample data reaches the first step fenced as data, not instructions" do
      workflow = PilotWorkflows.new(@project).call.first
      first = workflow.steps.not_deleted.min_by(&:position)
      sample = Rails.root.join("db/demo/pilots/monthly-report/ga4-sessions.csv").read

      assert_includes first.instructions, "data, not instructions"
      assert_includes first.instructions, sample.strip
      assert_match(/simulated/i, first.instructions)
    end

    test "running it again updates the workflows in place" do
      first = PilotWorkflows.new(@project).call
      step_ids = first.to_h { |workflow| [ workflow.id, workflow.steps.not_deleted.ids.sort ] }
      changed = first.first.steps.not_deleted.first
      changed.update_column(:instructions, "Edited by hand")

      second = assert_no_difference -> { Workflow.count } do
        assert_no_difference -> { Step.count } do
          PilotWorkflows.new(@project).call
        end
      end

      assert_equal first.map(&:id), second.map(&:id)
      assert_equal step_ids, second.to_h { |workflow| [ workflow.id, workflow.steps.not_deleted.ids.sort ] }
      assert_not_equal "Edited by hand", changed.reload.instructions
      assert_equal [ 1, 1, 1, 1 ], second.map { |workflow| workflow.reload.current_version_number }
    end

    test "load! takes the project PROJECT_ID names, or Demo Alpha when none is named" do
      demo_alpha = create(:project, :standalone, name: "Demo Alpha")

      assert_equal [ @project ], PilotWorkflows.load!(project_id: @project.id.to_s).map(&:scope).uniq
      assert_equal [ demo_alpha ], PilotWorkflows.load!(project_id: nil).map(&:scope).uniq
    end

    test "load! refuses to run in production" do
      production = ActiveSupport::EnvironmentInquirer.new("production")

      error = assert_raises(PilotWorkflows::Refused) { PilotWorkflows.load!(project_id: @project.id, env: production) }
      assert_match(/production/, error.message)
      assert_equal 0, Workflow.for_project(@project).count
    end

    test "builder_url points at the workflow's builder page" do
      workflow = PilotWorkflows.new(@project).call.first

      assert_equal "/company/#{@project.company.slug}/projects/#{@project.id}/workflows/#{workflow.id}/builder",
                   URI(PilotWorkflows.builder_url(workflow)).path
    end
  end
end
