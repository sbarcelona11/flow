# frozen_string_literal: true

require "test_helper"

class InheritedStepSettingsTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @owner = create(:user, :admin, company: @company)
    @ana = create(:user, company: @company)
    @actor = Versions::Actor.ui(@owner)
    @project = create(:project, company: @company, owner: @owner)
    @project.add_collaborator(@ana)
    @item = create(:config_item, scope: @project, name: "API_KEY", item_type: :secret, value: "sk-test")
    @project.update!(settings: { "http_allowed_hosts" => [ "api.example.com" ] })
    @workflow = create(:workflow, scope: @project, name: "Report")
    @approval = create(:step, workflow: @workflow, position: 1, kind: "approval", agent: nil, name: "Approve",
                              kind_config: { "timeout_seconds" => 3600, "reviewers" => [ { "type" => "user", "id" => @ana.id } ] })
    with_feature(:workflow_action_steps, true, company: @company) do
      @fetch = create(:step, workflow: @workflow, position: 2, kind: "action", agent: nil, name: "Fetch",
                             kind_config: { "target" => "http_request", "secret_id" => @item.id,
                                            "arguments" => { "url" => "https://api.example.com/v1" } })
    end
    Versions.ensure_baseline!(@workflow)
  end

  def reviewer_leaves! = @project.remove_collaborator(@ana)

  def host_removed! = @project.update!(settings: { "http_allowed_hosts" => [ "other.example.org" ] })

  def kept(workflow)
    workflow.steps.not_deleted.order(:position).map { |step| [ step.name, step.kind_config.slice("reviewers", "secret_id") ] }
  end

  test "a draft is created after a named reviewer left and after the host left the allow-list" do
    reviewer_leaves!
    host_removed!

    with_feature(:workflow_action_steps, true, company: @company) do
      draft = WorkflowDrafts.open!(@workflow, actor: @actor)

      assert_equal kept(@workflow), kept(draft)
    end
  end

  test "a draft and a same-project duplicate are created after only the host left the allow-list" do
    host_removed!

    with_feature(:workflow_action_steps, true, company: @company) do
      assert_equal kept(@workflow), kept(WorkflowDrafts.open!(@workflow, actor: @actor))
      assert_equal kept(@workflow), kept(WorkflowDuplicator.new(@workflow, target_scope: @project, reviewer: nil).duplicate!)
    end
  end

  test "a same-project duplicate keeps the reviewers and the secret after they left" do
    reviewer_leaves!
    host_removed!

    with_feature(:workflow_action_steps, true, company: @company) do
      copy = WorkflowDuplicator.new(@workflow, target_scope: @project, reviewer: nil).duplicate!

      assert_equal kept(@workflow), kept(copy)
    end
  end

  test "a revert to a version that named a reviewer and a host that have since left succeeds" do
    with_feature(:workflow_action_steps, true, company: @company) do
      Versions.save!(@workflow, actor: @actor) { @workflow.update!(description: "v1") }
      v1 = @workflow.latest_version
      Versions.save!(@workflow, actor: @actor) do
        @approval.update!(kind_config: { "timeout_seconds" => 3600 })
        @fetch.update!(kind_config: @fetch.kind_config.except("secret_id"))
      end
      reviewer_leaves!
      host_removed!

      Versions.revert!(@workflow, to: v1, actor: @actor)

      assert_equal [ { "type" => "user", "id" => @ana.id } ], @approval.reload.kind_config["reviewers"]
      assert_equal @item.id, @fetch.reload.kind_config["secret_id"]
    end
  end

  test "adding a new ineligible reviewer or a new unlisted host is still refused" do
    stranger = create(:user, company: @company)
    with_feature(:workflow_action_steps, true, company: @company) do
      @approval.kind_config = @approval.kind_config.merge("reviewers" => [ { "type" => "user", "id" => stranger.id } ])
      assert_not @approval.valid?
      assert_match(/can't decide in this project/, @approval.errors.full_messages.join)

      @fetch.kind_config = @fetch.kind_config.merge("arguments" => { "url" => "https://elsewhere.example.net/v1" })
      assert_not @fetch.valid?
      assert_match(/allowed hosts/, @fetch.errors.full_messages.join)
    end
  end
end
