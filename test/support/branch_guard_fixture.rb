# frozen_string_literal: true

# A run whose condition took `else`, with one step of each kind hanging off its `then` branch: the
# steps CheckSkipActivity would skip, and the ones these tests start as if it had failed. The condition
# runs after an approved approval (@gate), and the send depends on it too, so the send's own approval
# check passes: only the branch guard stands between it and the call (an approval upstream of the condition).
module BranchGuardFixture
  CONDITION_CONFIG = { "target" => "condition", "expression" => "a", "arguments" => { "a" => "{{context:a}}" } }.freeze
  SEND_CONFIG = { "target" => "branch_guard_probe_operation", "probe_id" => 7, "arguments" => { "q" => "hi" }, "effect" => "send" }.freeze

  # The step must pass the model's target check; the pipeline tests hand SEND_CONFIG to the pipeline directly.
  STEP_SEND_CONFIG = { "target" => "transform", "expression" => "`true`", "output_format" => "json", "output_name" => "t.json",
                       "arguments" => {} }.freeze

  def build_branch_guard_run(verdict: "else")
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    create(:agent_credential, user: @user, company: @company)
    with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        @gate = @workflow.steps.create!(name: "Approve the post", position: 9, kind: "approval", agent: nil, kind_config: { "timeout_seconds" => 3600, "reviewers" => [ { "type" => "user", "id" => @user.id } ] })
        @condition = @workflow.steps.create!(name: "Is LinkedIn on", kind: "action", agent: nil, kind_config: CONDITION_CONFIG,
                                             depends_on_step_ids: [ @gate.id ])
        @send = then_step(name: "Send", position: 2, kind: "action", agent: nil, kind_config: STEP_SEND_CONFIG)
        @send.update!(depends_on_step_ids: [ @condition.id, @gate.id ])
        @agent = then_step(name: "Agent", position: 3, kind: "agent")
        @approval = then_step(name: "Approve", position: 4, kind: "approval", agent: nil, kind_config: { "timeout_seconds" => 3600, "reviewers" => [ { "type" => "user", "id" => @user.id } ] })
        @wait = then_step(name: "Wait", position: 5, kind: "wait", agent: nil, kind_config: { "delay_seconds" => 60 })
      end
    end
    @run = WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :web)
    assert @run.persisted?, @run.errors.full_messages.to_sentence
    create(:step_run, :completed, workflow_run: @run, step: @gate, decision: "approved")
    create(:step_run, workflow_run: @run, step: @condition, state: "completed", branch_verdict: verdict)
    @send_run, @agent_run, @approval_run, @wait_run = [ @send, @agent, @approval, @wait ].map do |step|
      create(:step_run, workflow_run: @run, step: step)
    end
  end

  def then_step(**attrs)
    @workflow.steps.create!(depends_on_step_ids: [ @condition.id ], branch_dependencies: { @condition.id.to_s => "then" }, **attrs)
  end
end
