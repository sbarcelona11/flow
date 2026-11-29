# frozen_string_literal: true

require "test_helper"

class StepTest < ActiveSupport::TestCase
  SEARCH_SCHEMA = { "type" => "object", "properties" => { "query" => { "type" => "string" }, "limit" => { "type" => "integer" } },
                    "required" => [ "query" ] }.freeze

  setup do
    @company = create(:company)
    @project = create(:project, company: @company, owner: create(:user, company: @company))
    @workflow = create(:workflow, scope: @project)
  end

  test "valid with required attributes" do
    step = build(:step, workflow: @workflow, position: 1)
    assert step.valid?
  end

  test "invalid without name" do
    step = build(:step, workflow: @workflow, name: nil)
    assert_not step.valid?
  end

  test "a new step without a position is appended rather than rejected" do
    create(:step, workflow: @workflow, position: 4)

    step = create(:step, workflow: @workflow, position: nil)

    assert_equal 5, step.position
  end

  # Soft-deleted steps keep their position and the unique (workflow, position)
  # index still covers them, so the next free number cannot be read off the
  # visible list — which is how the builder kept colliding with a step the user
  # had already deleted.
  test "the appended position clears soft-deleted steps too" do
    create(:step, workflow: @workflow, position: 1)
    deleted = create(:step, workflow: @workflow, position: 2)
    deleted.soft_delete!

    step = create(:step, workflow: @workflow, position: nil)

    assert_equal 3, step.position, "position 2 is still taken by the deleted step's row"
    # The client cannot see the row it has to skip — which is the whole point.
    assert_equal [ 1, 3 ], @workflow.steps.not_deleted.pluck(:position)
  end

  test "position cannot be cleared once the step exists" do
    step = create(:step, workflow: @workflow, position: 1)

    assert_not step.update(position: nil)
  end

  test "unique position per workflow" do
    create(:step, workflow: @workflow, position: 1)
    duplicate = build(:step, workflow: @workflow, position: 1)
    assert_not duplicate.valid?
  end

  test "same position in different workflows" do
    other = create(:workflow, scope: @project)
    create(:step, workflow: @workflow, position: 1)
    step = build(:step, workflow: other, position: 1)
    assert step.valid?
  end

  test "ordered by position by default" do
    create(:step, workflow: @workflow, position: 3, name: "Third")
    create(:step, workflow: @workflow, position: 1, name: "First")
    create(:step, workflow: @workflow, position: 2, name: "Second")
    names = @workflow.steps.pluck(:name)
    assert_equal %w[First Second Third], names
  end

  test "enumerize skip_policy" do
    step = build(:step, workflow: @workflow, skip_policy: :manual)
    assert_equal "manual", step.skip_policy
  end

  test "enumerize on_failure" do
    step = build(:step, workflow: @workflow, on_failure: :retry)
    assert_equal "retry", step.on_failure
  end

  test "a step set to retry with no retries is saved to retry once" do
    step = create(:step, workflow: @workflow, on_failure: :retry, max_retries: 0)
    assert_equal 1, step.max_retries

    step.update!(max_retries: 3)
    assert_equal 3, step.reload.max_retries

    step.update!(on_failure: :fail, max_retries: 0)
    assert_equal 0, step.reload.max_retries
  end

  test "max_retries runs from 0 to MAX_RETRIES" do
    step = build(:step, workflow: @workflow, on_failure: :retry, max_retries: Step::MAX_RETRIES)
    assert step.valid?, step.errors.full_messages.to_sentence

    [ -1, Step::MAX_RETRIES + 1 ].each do |count|
      step.max_retries = count
      assert_not step.valid?, "#{count} should be refused"
      assert_includes step.errors.attribute_names, :max_retries
    end
  end

  test "agent is optional" do
    step = build(:step, workflow: @workflow, agent: nil)
    assert step.valid?
  end

  test "a step can be pinned to every runtime a user can connect" do
    CompanyMembership::AVAILABLE_AGENTS.each do |runtime|
      step = build(:step, workflow: @workflow, position: 1, required_agent_runtime: runtime)

      assert step.valid?, "#{runtime}: #{step.errors.full_messages.to_sentence}"
    end
  end

  test "an unknown runtime is rejected" do
    step = build(:step, workflow: @workflow, position: 1, required_agent_runtime: "vim")

    assert_not step.valid?
    assert step.errors.added?(:required_agent_runtime, :inclusion, value: "vim")
  end

  # --- reasoning_effort ---

  test "a reasoning effort is unset by default and a blank one is stored as unset" do
    assert_nil create(:step, workflow: @workflow).reasoning_effort
    assert_nil create(:step, workflow: @workflow, reasoning_effort: "").reasoning_effort
  end

  test "a reasoning effort the step's runtime takes for its model is valid" do
    step = build(:step, workflow: @workflow, required_agent_runtime: "kiro_cli", preferred_model: "claude-opus-5.5",
                        reasoning_effort: "high")

    assert step.valid?, step.errors.full_messages.to_sentence
  end

  test "a word that is no reasoning-effort level is rejected with one message" do
    step = build(:step, workflow: @workflow, required_agent_runtime: "kiro_cli", preferred_model: "claude-opus-5.5",
                        reasoning_effort: "turbo")

    assert_not step.valid?
    assert_equal [ "turbo is not available for kiro_cli with model claude-opus-5.5 (choose one of: low, medium, high, xhigh, max)" ],
                 step.errors[:reasoning_effort]
  end

  test "a level the step's runtime does not take is rejected, naming the ones it does" do
    step = build(:step, workflow: @workflow, required_agent_runtime: "gemini_cli", preferred_model: "gemini-3-pro",
                        reasoning_effort: "medium")

    assert_not step.valid?
    assert_includes step.errors[:reasoning_effort],
                    "medium is not available for gemini_cli with model gemini-3-pro (choose one of: low, high)"
  end

  # A level and its model are kept consistent: on the default model there is nothing to
  # check a level against, so it is refused.
  test "a level on a step left on the default model is refused" do
    step = build(:step, workflow: @workflow, required_agent_runtime: "claude_code", reasoning_effort: "high")

    assert_not step.valid?
    assert_includes step.errors[:reasoning_effort], "needs an explicitly chosen model"
  end

  test "a step takes a level once it names a model" do
    step = build(:step, workflow: @workflow, required_agent_runtime: "claude_code", preferred_model: "claude-opus-5",
                        reasoning_effort: "high")

    assert step.valid?, step.errors.full_messages.to_sentence
  end

  # Task #324: Cursor CLI refused `composer-2.5[effort=low]` and the step hung.
  test "a Cursor step takes no level: the effort is part of its model" do
    step = build(:step, workflow: @workflow, required_agent_runtime: "cursor_cli", preferred_model: "composer-2.5",
                        reasoning_effort: "low")

    assert_not step.valid?
    assert_includes step.errors[:reasoning_effort], "is not available for cursor_cli with model composer-2.5"
  end

  # Which levels a model takes comes from the vendor's catalogue for the account that runs
  # it, which a step does not know: the model pickers offer those, and the step is held to
  # what its CLI takes at all.
  test "the level is checked against what the runtime's CLI takes, not against one model" do
    assert build(:step, workflow: @workflow, required_agent_runtime: "kiro_cli", preferred_model: "claude-sonnet-4.6",
                        reasoning_effort: "xhigh").valid?
  end

  test "a level on a step that leaves its runtime to resolution is refused" do
    step = build(:step, workflow: @workflow, preferred_model: "gpt-6-sol", reasoning_effort: "ultra")

    assert_not step.valid?
    assert_includes step.errors[:reasoning_effort], "needs an explicitly chosen runtime"
  end

  test "clearing the model or the runtime under a saved level is refused, and clearing all of them is not" do
    step = create(:step, workflow: @workflow, required_agent_runtime: "kiro_cli", preferred_model: "claude-opus-5.5",
                         reasoning_effort: "high")

    assert_not step.update(preferred_model: nil)
    assert_includes step.errors[:reasoning_effort], "needs an explicitly chosen model"
    assert_not step.update(preferred_model: "claude-opus-5.5", required_agent_runtime: nil)
    assert_includes step.errors[:reasoning_effort], "needs an explicitly chosen runtime"

    assert step.update(required_agent_runtime: nil, preferred_model: nil, reasoning_effort: nil),
           step.errors.full_messages.to_sentence
  end

  test "changing the runtime or the model under a saved level the new pair does not take is refused" do
    step = create(:step, workflow: @workflow, required_agent_runtime: "claude_code", preferred_model: "claude-opus-5.5",
                         reasoning_effort: "xhigh")

    assert_not step.update(required_agent_runtime: "gemini_cli")
    assert_equal "claude_code", step.reload.required_agent_runtime

    assert step.update(required_agent_runtime: "kiro_cli"), step.errors.full_messages.to_sentence
    assert_not step.update(required_agent_runtime: "cursor_cli")
    assert_equal "xhigh", step.reload.reasoning_effort
  end

  test "the level is checked on every save, not only when its inputs change" do
    step = create(:step, workflow: @workflow, required_agent_runtime: "kiro_cli", preferred_model: "claude-opus-5.5",
                         reasoning_effort: "high")
    step.update_column(:reasoning_effort, "ultra")

    assert_not step.update(name: "Renamed")
    assert_includes step.errors[:reasoning_effort].first, "ultra is not available for kiro_cli"
  end

  test "nested sub_steps via accepts_nested_attributes" do
    step = create(:step, workflow: @workflow, position: 1, sub_steps_attributes: [
      { name: "Sub 1", position: 1 },
      { name: "Sub 2", position: 2 }
    ])
    assert_equal 2, step.sub_steps.count
  end

  test "destroy soft-deletes a step that never ran, keeping its id and sub-steps" do
    step = create(:step, workflow: @workflow, position: 1)
    sub = create(:sub_step, step: step, position: 1)

    assert_no_difference [ "Step.count", "SubStep.count" ] do
      step.destroy
    end
    assert step.reload.deleted?
    assert_equal step, sub.reload.step
  end

  test "steps that would wait on each other are rejected, naming the cycle" do
    build_step = create(:step, workflow: @workflow, name: "Build", position: 1)
    test_step = create(:step, workflow: @workflow, name: "Test", position: 2, depends_on_step_ids: [ build_step.id ])

    assert_not build_step.update(depends_on_step_ids: [ test_step.id ])
    assert_includes build_step.errors[:depends_on_step_ids], "would create a cycle: Build → Test → Build"
  end

  test "a longer cycle is rejected too" do
    first = create(:step, workflow: @workflow, name: "First", position: 1)
    second = create(:step, workflow: @workflow, name: "Second", position: 2, depends_on_step_ids: [ first.id ])
    third = create(:step, workflow: @workflow, name: "Third", position: 3, depends_on_step_ids: [ second.id ])

    assert_not first.update(depends_on_step_ids: [ third.id ])
    assert_includes first.errors[:depends_on_step_ids], "would create a cycle: First → Third → Second → First"
  end

  test "a diamond is not a cycle" do
    root = create(:step, workflow: @workflow, name: "Root", position: 1)
    left = create(:step, workflow: @workflow, name: "Left", position: 2, depends_on_step_ids: [ root.id ])
    right = create(:step, workflow: @workflow, name: "Right", position: 3, depends_on_step_ids: [ root.id ])

    assert create(:step, workflow: @workflow, name: "Join", position: 4, depends_on_step_ids: [ left.id, right.id ]).valid?
    assert right.update(depends_on_step_ids: [ root.id, left.id ])
  end

  test "destroy returns false when another active step depends on it" do
    step_a = create(:step, workflow: @workflow, position: 1)
    create(:step, workflow: @workflow, position: 2, depends_on_step_ids: [ step_a.id ])

    result = step_a.destroy
    refute result
    assert step_a.errors[:base].any?
    assert Step.exists?(step_a.id)
  end

  test "destroy succeeds when dependent step is already soft-deleted" do
    step_a = create(:step, workflow: @workflow, position: 1)
    step_b = create(:step, workflow: @workflow, position: 2, depends_on_step_ids: [ step_a.id ])
    step_b.soft_delete!

    step_a.destroy
    assert step_a.reload.deleted?
  end

  test "rejects agents, tools, MCP servers and repositories of another project" do
    other = create(:project, :standalone)
    step = build(:step, workflow: @workflow,
                        agent: create(:agent, scope: other),
                        tool_ids: [ create(:tool, scope: other).id ],
                        mcp_server_ids: [ create(:mcp_server, scope: other).id ],
                        repository_ids: [ create(:repository, scope: other).id ])

    assert_not step.valid?
    assert_equal %i[agent_id mcp_server_ids repository_ids tool_ids], step.errors.attribute_names.sort
  end

  test "accepts own resources and platform tools" do
    platform_tool = create(:tool, :system)
    step = build(:step, workflow: @workflow,
                        agent: create(:agent, scope: @project),
                        tool_ids: [ create(:tool, scope: @project).id, platform_tool.id ],
                        asset_ids: [ create(:asset, scope: @company).id ])

    assert step.valid?, step.errors.full_messages.to_sentence
  end

  test "a stale foreign id already on the step does not block an edit that sends the list again" do
    step = create(:step, workflow: @workflow)
    StepResourceLink.replace!(step, :mcp_server_id, [ create(:mcp_server, scope: create(:project, :standalone)).id ])
    step.reload

    assert step.update(name: "Renamed", mcp_server_ids: step.mcp_server_ids), step.errors.full_messages.to_sentence
  end

  test "upstream_step_ids is every live step it runs after, nearest first" do
    collect = create(:step, workflow: @workflow, name: "Collect")
    gone = create(:step, workflow: @workflow, name: "Gone")
    analyze = create(:step, workflow: @workflow, name: "Analyze", depends_on_step_ids: [ collect.id, gone.id ])
    report = create(:step, workflow: @workflow, name: "Report", depends_on_step_ids: [ analyze.id ])
    gone.update_column(:deleted_at, Time.current)

    assert_equal [ analyze.id, collect.id ], report.upstream_step_ids
    assert_empty collect.upstream_step_ids
  end

  test "asset specs are stored as arrays with the container prefix dropped, legacy strings included" do
    step = create(:step, workflow: @workflow, input_asset_specs: [ { "name" => "/workspace/assets/brief.md", "required" => true } ])
    step.update_column(:output_asset_specs, '[{"name":"/workspace/outputs/plan/prd.md","description":"x"}]')

    step.reload.update!(name: "Renamed")

    assert_equal [ { "name" => "brief.md", "required" => true } ], step.reload.input_asset_specs
    assert_equal [ { "name" => "plan/prd.md", "description" => "x" } ], step.output_asset_specs
  end

  test "an asset or MCP reference the instructions add must belong to the project" do
    other = create(:project, :standalone)
    foreign_asset = create(:asset, scope: other, created_by: create(:user))
    foreign_server = create(:mcp_server, scope: other)
    own_asset = create(:asset, scope: @project, created_by: create(:user))
    step = create(:step, workflow: @workflow)

    step.instructions = "Read {{asset:#{foreign_asset.id}}} and {{mcp:#{foreign_server.id}}}, then {{asset:#{own_asset.id}}}."

    assert_not step.valid?
    assert_includes step.errors[:instructions], "reference assets outside this project: #{foreign_asset.id}"
    assert_includes step.errors[:instructions], "reference mcp servers outside this project: #{foreign_server.id}"
  end

  test "tool, skill and config item references the instructions add must belong to the project too" do
    other = create(:project, :standalone)
    tool = create(:tool, scope: other)
    skill = create(:skill, scope: other)
    item = create(:config_item, scope: other)
    step = create(:step, workflow: @workflow)

    step.instructions = "{{tool:#{tool.id}}} {{skill:#{skill.id}}} {{config_item:#{item.id}}}"

    assert_not step.valid?
    assert_equal [ "reference tools outside this project: #{tool.id}", "reference skills outside this project: #{skill.id}",
                   "reference config items outside this project: #{item.id}" ], step.errors[:instructions]
  end

  test "a reference already saved does not block an unrelated edit" do
    foreign_asset = create(:asset, scope: create(:project, :standalone), created_by: create(:user))
    step = create(:step, workflow: @workflow)
    step.update_column(:instructions, "Read {{asset:#{foreign_asset.id}}}.")

    assert step.reload.update(instructions: "#{step.instructions} Then summarise."), step.errors.full_messages.to_sentence
  end

  test "a step's resource lists are kept as links to the resources, in their order" do
    first, second = create_list(:repository, 2, scope: @project)
    tool = create(:tool, scope: @project)
    step = create(:step, workflow: @workflow, repository_ids: [ second.id, first.id ], tool_ids: [ tool.id ])

    assert_equal [ second.id, first.id ], linked(step, :repository_id)
    assert_equal [ tool.id ], linked(step, :tool_id)

    step.update!(repository_ids: [ first.id ])

    assert_equal [ first.id ], linked(step, :repository_id)
    assert_equal [ tool.id ], linked(step, :tool_id), "a list the save did not touch keeps its links"
  end

  test "a deleted resource drops out of the links of every step that named it" do
    deleted, kept = create_list(:repository, 2, scope: @project)
    step = create(:step, workflow: @workflow, repository_ids: [ deleted.id, kept.id ])
    other = create(:step, workflow: @workflow, repository_ids: [ deleted.id ])

    deleted.destroy!

    assert_equal [ kept.id ], linked(step, :repository_id)
    assert_empty linked(other, :repository_id)
  end

  test "an assigned id whose resource is gone is dropped, not refused" do
    gone = create(:repository, scope: @project).tap(&:destroy!)
    live = create(:repository, scope: @project)
    step = create(:step, workflow: @workflow)

    step.update!(repository_ids: [ gone.id, live.id ])

    assert_equal [ live.id ], linked(step, :repository_id)
  end

  test "a step's lists are read from its links, so a deleted resource is no longer in them" do
    kept, deleted = create_list(:repository, 2, scope: @project)
    step = create(:step, workflow: @workflow, repository_ids: [ deleted.id, kept.id ])

    deleted.destroy!

    assert_equal [ kept.id ], step.reload.repository_ids
  end

  test "a list reads as assigned until the step is saved, then from its links" do
    repository = create(:repository, scope: @project)
    step = create(:step, workflow: @workflow)
    assert_empty step.repository_ids

    step.repository_ids = [ repository.id ]
    assert_equal [ repository.id ], step.repository_ids

    step.save!
    assert_equal [ repository.id ], step.repository_ids
  end

  test "a config item deleted since does not block saving the step" do
    item = create(:config_item, scope: @project)
    step = create(:step, workflow: @workflow, config_item_ids: [ item.id ])

    item.destroy!

    assert step.reload.update(name: "Renamed"), step.errors.full_messages.to_sentence
  end

  test "an approval step fills its default timeout and on_timeout" do
    step = create(:step, workflow: @workflow, kind: "approval", agent: nil)
    assert_equal({ "timeout_seconds" => 86_400, "on_timeout" => "fail", "allow_edit" => false, "max_revisions" => 0 }, step.kind_config)
    assert step.control?
  end

  test "an approval step normalises a legacy config to the same hash, in the same order" do
    step = build(:step, workflow: @workflow, kind: "approval", agent: nil,
                        kind_config: { "max_revisions" => 2, "allow_edit" => true, "on_timeout" => "approve", "timeout_seconds" => 600 })
    step.valid?

    assert_equal [ [ "timeout_seconds", 600 ], [ "on_timeout", "approve" ], [ "allow_edit", true ], [ "max_revisions", 2 ] ], step.kind_config.to_a
  end

  test "an approval step normalises reviewers and notify" do
    reviewer = { "type" => "user", "id" => 7 }
    step = build(:step, workflow: @workflow, kind: "approval", agent: nil,
                        kind_config: { "notify" => false, "reviewers" => [ reviewer, reviewer ], "unknown" => 1 })
    step.valid?

    assert_equal({ "timeout_seconds" => 86_400, "on_timeout" => "fail", "allow_edit" => false, "max_revisions" => 0,
                   "reviewers" => [ reviewer ], "notify" => false }, step.kind_config)
    assert_equal %w[timeout_seconds on_timeout allow_edit max_revisions reviewers notify], step.kind_config.keys
  end

  test "an approval step keeps every key APPROVAL_CONFIG_KEYS lists" do
    Step::APPROVAL_CONFIG_KEYS.each do |key|
      value = key == "reviewers" ? [ { "type" => "user", "id" => 7 } ] : "kept"
      step = build(:step, workflow: @workflow, kind: "approval", agent: nil, kind_config: { key => value })
      step.valid?

      assert_equal value, step.kind_config[key], "#{key} was dropped"
    end
  end

  test "an approval step keeps allow_edit and exposes it through its readers" do
    step = create(:step, workflow: @workflow, kind: "approval", agent: nil, kind_config: { "allow_edit" => true, "unknown" => 1 })

    assert step.reload.kind_config["allow_edit"]
    assert_not step.kind_config.key?("unknown")
    assert_predicate step, :approval_allow_edit?
    assert_equal 0, step.approval_max_revisions
    assert_not create(:step, workflow: @workflow, kind: "approval", agent: nil).approval_allow_edit?
  end

  test "an approval step refuses a non-boolean allow_edit" do
    step = build(:step, workflow: @workflow, kind: "approval", agent: nil, kind_config: { "allow_edit" => "yes" })

    assert_not step.valid?
    assert_includes step.errors[:kind_config].join, "allow_edit"
  end

  test "an approval step takes max_revisions from 0 to 5 and refuses other values" do
    [ 1, 5 ].each do |good|
      step = build(:step, workflow: @workflow, kind: "approval", agent: nil, kind_config: { "max_revisions" => good })
      assert step.valid?, step.errors.full_messages.to_sentence
    end

    [ 6, -1, "2" ].each do |bad|
      step = build(:step, workflow: @workflow, kind: "approval", agent: nil, kind_config: { "max_revisions" => bad })
      assert_not step.valid?, bad.inspect
      assert_includes step.errors[:kind_config].join, "max_revisions"
    end
  end

  test "an approval that allows revisions names the one agent step it re-runs" do
    producer = create(:step, workflow: @workflow, position: 1)
    wait = create(:step, workflow: @workflow, position: 2, kind: "wait", agent: nil, kind_config: { "delay_seconds" => 60 })
    approval = create(:step, workflow: @workflow, position: 3, kind: "approval", agent: nil,
                             depends_on_step_ids: [ producer.id, wait.id ], kind_config: { "max_revisions" => 2 })

    assert_equal producer, approval.approval_producer_step
    assert_equal 2, approval.approval_max_revisions
    assert_nil Approvals::RevisionRule.verify!(@workflow)
    assert_nil producer.approval_producer_step
  end

  test "an approval that allows revisions needs exactly one agent dependency" do
    first = create(:step, workflow: @workflow, position: 1)
    second = create(:step, workflow: @workflow, position: 2)
    approval = create(:step, workflow: @workflow, position: 3, kind: "approval", agent: nil,
                             depends_on_step_ids: [ first.id, second.id ], kind_config: { "max_revisions" => 1 })

    error = assert_raises(ActiveRecord::RecordInvalid) { Approvals::RevisionRule.verify!(@workflow) }
    assert_equal approval, error.record
    assert_includes error.record.errors[:kind_config].join, "exactly one agent step"
    assert_nil approval.approval_producer_step

    approval.update!(depends_on_step_ids: [])
    assert_raises(ActiveRecord::RecordInvalid) { Approvals::RevisionRule.verify!(@workflow) }

    approval.update!(kind_config: { "max_revisions" => 0 })
    assert_nil Approvals::RevisionRule.verify!(@workflow)
  end

  test "an approval that allows revisions must be the only step that waits on its agent step" do
    producer = create(:step, workflow: @workflow, position: 1)
    create(:step, workflow: @workflow, position: 2, kind: "approval", agent: nil,
                  depends_on_step_ids: [ producer.id ], kind_config: { "max_revisions" => 1 })
    sibling = create(:step, workflow: @workflow, position: 3, depends_on_step_ids: [ producer.id ])

    error = assert_raises(ActiveRecord::RecordInvalid) { Approvals::RevisionRule.verify!(@workflow) }
    assert_includes error.record.errors[:kind_config].join, "only step that waits on"

    sibling.soft_delete!
    assert_nil Approvals::RevisionRule.verify!(@workflow)
  end

  test "an approval that allows revisions refuses an agent step skipped when its outputs exist" do
    producer = create(:step, workflow: @workflow, position: 1, skip_policy: "if_outputs_exist")
    create(:step, workflow: @workflow, position: 2, kind: "approval", agent: nil,
                  depends_on_step_ids: [ producer.id ], kind_config: { "max_revisions" => 1 })

    error = assert_raises(ActiveRecord::RecordInvalid) { Approvals::RevisionRule.verify!(@workflow) }
    assert_includes error.record.errors[:kind_config].join, "if_outputs_exist"
  end

  test "a workflow write is refused when it breaks the revision rule" do
    producer = create(:step, workflow: @workflow, position: 1)
    create(:step, workflow: @workflow, position: 2, kind: "approval", agent: nil,
                  depends_on_step_ids: [ producer.id ], kind_config: { "max_revisions" => 1 })

    assert_raises(ActiveRecord::RecordInvalid) do
      Versions.save!(@workflow, actor: nil) do
        create(:step, workflow: @workflow, position: 3, depends_on_step_ids: [ producer.id ])
      end
    end
  end

  test "an approval step refuses a timeout outside 60..518400 seconds" do
    step = build(:step, workflow: @workflow, kind: "approval", agent: nil, kind_config: { "timeout_seconds" => 30 })
    assert_not step.valid?
    assert_includes step.errors[:kind_config].join, "timeout_seconds"
  end

  test "an approval step's timeout ends within six days, before the run's own seven-day timeout" do
    longest = build(:step, workflow: @workflow, kind: "approval", agent: nil, kind_config: { "timeout_seconds" => 518_400 })
    too_long = build(:step, workflow: @workflow, kind: "approval", agent: nil, kind_config: { "timeout_seconds" => 518_401 })
    assert longest.valid?, longest.errors.full_messages.to_sentence
    assert_not too_long.valid?
    assert_includes too_long.errors[:kind_config].join, "between 60 and 518400"
  end

  test "a wait step's delay ends within six days, before the run's own seven-day timeout" do
    longest = build(:step, workflow: @workflow, kind: "wait", agent: nil, kind_config: { "delay_seconds" => 518_400 })
    too_long = build(:step, workflow: @workflow, kind: "wait", agent: nil, kind_config: { "delay_seconds" => 518_401 })
    assert longest.valid?, longest.errors.full_messages.to_sentence
    assert_not too_long.valid?
    assert_includes too_long.errors[:kind_config].join, "between 1 and 518400"
  end

  test "a wait step needs exactly one of delay_seconds and until_context_key" do
    both = build(:step, workflow: @workflow, kind: "wait", agent: nil,
                        kind_config: { "delay_seconds" => 60, "until_context_key" => "publish_at" })
    neither = build(:step, workflow: @workflow, kind: "wait", agent: nil, kind_config: {})
    assert_not both.valid?
    assert_not neither.valid?
  end

  test "a wait step refuses a context key that is not dotted snake case" do
    step = build(:step, workflow: @workflow, kind: "wait", agent: nil, kind_config: { "until_context_key" => "Publish At" })
    assert_not step.valid?
  end

  test "an approval step refuses an on_timeout other than fail or skip, and accepts skip" do
    invalid = build(:step, workflow: @workflow, kind: "approval", agent: nil,
                           kind_config: { "timeout_seconds" => 3600, "on_timeout" => "approve" })
    skip = build(:step, workflow: @workflow, kind: "approval", agent: nil,
                        kind_config: { "timeout_seconds" => 3600, "on_timeout" => "skip" })

    assert_not invalid.valid?
    assert_includes invalid.errors[:kind_config].join, "on_timeout must be one of: fail, skip"
    assert skip.valid?, skip.errors.full_messages.to_sentence
  end

  test "a wait step accepts a delay or a dotted context key, and refuses a delay of zero" do
    delay = build(:step, workflow: @workflow, kind: "wait", agent: nil, kind_config: { "delay_seconds" => 600 })
    key = build(:step, workflow: @workflow, kind: "wait", agent: nil,
                       kind_config: { "until_context_key" => "campaign.publish_at" })
    zero = build(:step, workflow: @workflow, kind: "wait", agent: nil, kind_config: { "delay_seconds" => 0 })

    assert delay.valid?, delay.errors.full_messages.to_sentence
    assert key.valid?, key.errors.full_messages.to_sentence
    assert_not zero.valid?
    assert_includes zero.errors[:kind_config].join, "delay_seconds must be an integer between 1 and 518400"
  end

  test "a control step refuses a preferred model" do
    step = build(:step, workflow: @workflow, kind: "wait", agent: nil, preferred_model: "claude-sonnet-4-5",
                        kind_config: { "delay_seconds" => 600 })

    assert_not step.valid?
    assert_includes step.errors[:preferred_model], "cannot be set on a wait step"
  end

  test "a control step cannot carry an agent, a runtime, outputs, retries or a skip policy" do
    step = build(:step, workflow: @workflow, kind: "approval", agent: create(:agent, scope: @project),
                        required_agent_runtime: "claude_code", output_asset_specs: [ { "name" => "a.md" } ],
                        on_failure: "retry", max_retries: 2, skip_policy: "if_outputs_exist")
    assert_not step.valid?
    %i[agent_id required_agent_runtime output_asset_specs on_failure skip_policy].each do |field|
      assert step.errors[field].any?, "expected an error on #{field}"
    end
  end

  test "a control step always allows a non-interactive run" do
    step = create(:step, workflow: @workflow, kind: "approval", allow_non_interactive: false)

    assert step.allow_non_interactive
  end

  test "a control step drops the agent-only resources, inputs and BMAD it was given" do
    tool = create(:tool, scope: @project)
    step = create(:step, workflow: @workflow, tool_ids: [ tool.id ], bmad_enabled: true,
                         input_asset_specs: [ { "name" => "brief.md" } ])

    step.update!(kind: "wait", kind_config: { "delay_seconds" => 60 })

    step.reload
    assert_empty step.tool_ids
    assert_empty linked(step, :tool_id)
    assert_not step.bmad_enabled
    assert_empty step.input_asset_specs
  end

  test "an action step keeps one output spec named after output_name" do
    with_feature(:workflow_action_steps, true, company: @company) do
      default = create(:step, workflow: @workflow, kind: "action", agent: nil, kind_config: action_config,
                              output_asset_specs: [ { "name" => "a.md" }, { "name" => "b.md" } ])
      named = create(:step, workflow: @workflow, kind: "action", agent: nil,
                            kind_config: action_config("output_name" => "report/out.json"))

      assert_equal [ "result.json" ], default.output_asset_specs.map { |spec| spec["name"] }
      assert_equal "result.json", default.kind_config["output_name"]
      assert_equal [ "report/out.json" ], named.output_asset_specs.map { |spec| spec["name"] }
    end
  end

  test "an action step is unattended and has no agent" do
    with_feature(:workflow_action_steps, true, company: @company) do
      step = create(:step, workflow: @workflow, kind: "action", agent: create(:agent, scope: @project),
                           required_agent_runtime: "claude_code", preferred_model: "claude-sonnet-4-5",
                           on_failure: "retry", max_retries: 2, skip_policy: "if_outputs_exist",
                           kind_config: action_config)

      assert step.allow_non_interactive
      assert_nil step.agent_id
      assert_nil step.required_agent_runtime
      assert_nil step.preferred_model
      assert_equal "fail", step.on_failure
      assert_equal "never", step.skip_policy
      assert step.action?
      assert_not step.runs_session?
      assert_not step.control?
    end
  end

  test "an action step refuses an unknown effect" do
    with_feature(:workflow_action_steps, true, company: @company) do
      step = build_action
      step.kind_config = action_config("effect" => "explode")

      assert_not step.valid?
      assert_includes step.errors[:kind_config].join, "effect"
    end
  end

  test "an action step refuses arguments that are not an object" do
    with_feature(:workflow_action_steps, true, company: @company) do
      step = build_action
      step.kind_config = action_config("arguments" => [ 1 ])

      assert_not step.valid?
      assert_includes step.errors[:kind_config].join, "arguments"
    end
  end

  test "an action step refuses an output name that is not a relative file name" do
    with_feature(:workflow_action_steps, true, company: @company) do
      step = build_action
      step.kind_config = action_config("output_name" => "../x.json")

      assert_not step.valid?
      assert_includes step.errors[:kind_config].join, "output_name"
    end
  end

  test "an action step needs the identifiers of its target" do
    with_feature(:workflow_action_steps, true, company: @company) do
      mcp = build_action
      mcp.kind_config = action_config("tool" => nil)
      wrapper = build_action
      wrapper.kind_config = action_config("target" => "wrapper", "mcp_server_id" => nil, "tool" => nil)

      assert_not mcp.valid?
      assert_not wrapper.valid?
      assert_includes wrapper.errors[:kind_config].join, "tool_id"
    end
  end

  test "an action whose tool is not in the project is refused" do
    foreign = create(:mcp_server, :with_tool_schemas, scope: create(:project, :standalone))
    wrapper_elsewhere = create(:tool, scope: create(:project, :standalone))
    with_feature(:workflow_action_steps, true, company: @company) do
      [ action_config("mcp_server_id" => foreign.id), action_config("tool" => "unknown"),
        action_config("target" => "wrapper", "tool_id" => wrapper_elsewhere.id) ].each do |config|
        step = build_action(kind_config: config)

        assert_not step.valid?
        assert_includes step.errors[:base], "The action's tool is not available in this project."
      end
    end
  end

  test "an action can't lower the tool's effect" do
    wrapper = create(:tool, scope: @project)
    with_feature(:workflow_action_steps, true, company: @company) do
      destructive = build_action(kind_config: action_config("tool" => "delete_invoice", "effect" => "send"))
      wrapper_read = build_action(kind_config: action_config("target" => "wrapper", "tool_id" => wrapper.id, "effect" => "read"))
      stricter = build_action(kind_config: action_config("effect" => "write"))

      assert_not destructive.valid?
      assert_equal [ "The effect can't be lower than the tool's own (irreversible)." ], destructive.errors.full_messages
      assert_not wrapper_read.valid?
      assert_includes wrapper_read.errors[:base], "The effect can't be lower than the tool's own (write)."
      assert stricter.valid?, stricter.errors.full_messages.to_sentence
    end
  end

  test "an irreversible action without an approval dependency is refused" do
    with_feature(:workflow_action_steps, true, company: @company) do
      agent_step = create(:step, workflow: @workflow)
      action = create(:step, workflow: @workflow, kind: "action", agent: nil, depends_on_step_ids: [ agent_step.id ],
                             kind_config: action_config("tool" => "delete_invoice", "effect" => "irreversible"))

      error = assert_raises(ActiveRecord::RecordInvalid) { Actions::Governance.verify!(@workflow) }

      assert_equal action, error.record
      assert_includes error.record.errors[:base], "An irreversible action must run after an approval step that stops the run when no one approves."
    end
  end

  test "a DELETE action without a blocking approval is refused" do
    operation = create(:api_operation, api_connector: create(:api_connector, scope: @project), http_method: "DELETE",
                                       path: "/charges", effect: "write")
    config = { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "irreversible" }
    with_feature(:workflow_action_steps, true, company: @company) do
      lowered = build_action(kind_config: config.merge("effect" => "read"))
      assert_not lowered.valid?
      assert_includes lowered.errors[:base], "The effect can't be lower than the tool's own (write)."

      action = create(:step, workflow: @workflow, kind: "action", agent: nil, kind_config: config)
      assert_equal({ "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "irreversible",
                     "arguments" => {}, "output_name" => "result.json" }, action.kind_config)

      error = assert_raises(ActiveRecord::RecordInvalid) { Actions::Governance.verify!(@workflow) }
      assert_equal action, error.record
      assert_includes error.record.errors[:base], "An irreversible action must run after an approval step that stops the run when no one approves."

      action.update!(depends_on_step_ids: [ approval_step.id ])
      assert_nil Actions::Governance.verify!(@workflow)
    end
  end

  test "a REST action needs an operation of the project's enabled connectors" do
    foreign = create(:api_operation)
    archived = create(:api_connector, scope: @project)
    archived_operation = create(:api_operation, api_connector: archived)
    archived.archive!
    with_feature(:workflow_action_steps, true, company: @company) do
      missing_id = build_action(kind_config: { "target" => "rest_operation", "effect" => "read" })
      assert_not missing_id.valid?
      assert_includes missing_id.errors[:kind_config].join, "api_operation_id"

      [ foreign, archived_operation ].each do |operation|
        step = build_action(kind_config: { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "read" })

        assert_not step.valid?
        assert_includes step.errors[:base], "The action's tool is not available in this project."
      end
    end
  end

  test "an irreversible action that depends on an approval step is accepted" do
    with_feature(:workflow_action_steps, true, company: @company) do
      gate = approval_step
      create(:step, workflow: @workflow, kind: "action", agent: nil, depends_on_step_ids: [ gate.id ],
                    kind_config: action_config("tool" => "delete_invoice", "effect" => "irreversible"))
      create(:step, workflow: @workflow, kind: "action", agent: nil, kind_config: action_config("effect" => "write"))

      assert_nil Actions::Governance.verify!(@workflow)
    end
  end

  test "a send action whose approval step is deleted or changed kind is refused" do
    with_feature(:workflow_action_steps, true, company: @company) do
      gate = approval_step
      create(:step, workflow: @workflow, kind: "action", agent: nil, depends_on_step_ids: [ gate.id ],
                    kind_config: action_config("effect" => "send"))
      gate.update!(kind: "agent", kind_config: {})

      error = assert_raises(ActiveRecord::RecordInvalid) { Actions::Governance.verify!(@workflow) }
      assert_includes error.record.errors[:base], "A send action must run after an approval step that stops the run when no one approves."
    end
  end

  test "an approval that is skipped on timeout or on rejection does not count" do
    with_feature(:workflow_action_steps, true, company: @company) do
      skip_on_timeout = create(:step, workflow: @workflow, kind: "approval", agent: nil,
                                      kind_config: { "timeout_seconds" => 3600, "on_timeout" => "skip" })
      skip_on_reject = create(:step, workflow: @workflow, kind: "approval", agent: nil, on_failure: "skip",
                                     kind_config: { "timeout_seconds" => 3600, "on_timeout" => "fail" })
      action = create(:step, workflow: @workflow, kind: "action", agent: nil, depends_on_step_ids: [ skip_on_timeout.id ],
                             kind_config: action_config("effect" => "send"))

      error = assert_raises(ActiveRecord::RecordInvalid) { Actions::Governance.verify!(@workflow) }
      assert_equal [ "A send action must run after an approval step that stops the run when no one approves." ],
                   error.record.errors.full_messages

      action.update!(depends_on_step_ids: [ skip_on_reject.id ])
      assert_raises(ActiveRecord::RecordInvalid) { Actions::Governance.verify!(@workflow) }

      action.update!(depends_on_step_ids: [ skip_on_reject.id, approval_step.id ])
      assert_nil Actions::Governance.verify!(@workflow)
    end
  end

  test "an action step's kind_config can't change while workflow_action_steps is off" do
    step = with_feature(:workflow_action_steps, true, company: @company) do
      create(:step, workflow: @workflow, kind: "action", agent: nil, kind_config: action_config("effect" => "send"))
    end

    assert_not step.update(kind_config: action_config("effect" => "read"))
    assert_includes step.errors[:kind], "Action steps are not enabled for this company."
    assert step.reload.update(name: "Renamed"), step.errors.full_messages.to_sentence
  end

  test "arguments that break the tool's schema are refused" do
    with_feature(:workflow_action_steps, true, company: @company) do
      wrong_type = build_action(kind_config: action_config("arguments" => { "query" => "x", "limit" => "ten" }))
      missing = build_action(kind_config: action_config("arguments" => { "limit" => 3 }))
      unknown = build_action(kind_config: action_config("arguments" => { "query" => "x", "colour" => "red" }))
      fine = build_action(kind_config: action_config("arguments" => { "query" => "x", "limit" => 3 }))

      [ wrong_type, missing, unknown ].each do |step|
        assert_not step.valid?
        assert_match(/\AArguments don't match the tool: /, step.errors[:base].join)
      end
      assert_includes unknown.errors[:base].join, "colour"
      assert fine.valid?, fine.errors.full_messages.to_sentence
    end
  end

  test "arguments with a context placeholder skip type checks" do
    with_feature(:workflow_action_steps, true, company: @company) do
      placeholder = build_action(kind_config: action_config("arguments" => { "limit" => "{{context:invoice.count}}" }))
      unknown = build_action(kind_config: action_config("arguments" => { "colour" => "{{context:invoice.colour}}" }))

      assert placeholder.valid?, placeholder.errors.full_messages.to_sentence
      assert_not unknown.valid?
      assert_includes unknown.errors[:base].join, "colour"
    end
  end

  test "a Wrapper that takes a repository can't run as an action" do
    wrapper = create(:tool, scope: @project, input_schema: { "type" => "object",
                                                             "properties" => { "repository_id" => { "type" => "integer" } } })
    with_feature(:workflow_action_steps, true, company: @company) do
      step = build_action(kind_config: action_config("target" => "wrapper", "tool_id" => wrapper.id, "effect" => "write"))

      assert_not step.valid?
      assert_includes step.errors[:base], "Wrappers that use a repository can't run as actions."
    end
  end

  test "an action on a server whose tools were not listed yet is accepted until they are" do
    unprobed = create(:mcp_server, scope: @project)
    with_feature(:workflow_action_steps, true, company: @company) do
      step = build_action(kind_config: action_config("mcp_server_id" => unprobed.id, "tool" => "anything",
                                                     "arguments" => { "x" => 1 }))

      assert step.valid?, step.errors.full_messages.to_sentence
    end
  end

  test "an action whose target is unchanged is not checked again" do
    with_feature(:workflow_action_steps, true, company: @company) do
      step = create(:step, workflow: @workflow, kind: "action", agent: nil, kind_config: action_config)
      action_server.update!(archived_at: Time.current)

      assert step.reload.update(name: "Renamed"), step.errors.full_messages.to_sentence
      assert_not step.update(kind_config: action_config("effect" => "write"))
    end
  end

  test "an action step is refused while workflow_action_steps is off" do
    step = build_action

    assert_not step.valid?
    assert_includes step.errors[:kind], "Action steps are not enabled for this company."
  end

  test "a canvas position is nil or an {x, y} of finite numbers within bounds" do
    [ nil, { "x" => 0, "y" => 0 }, { "x" => -99_999.5, "y" => 100_000 }, { x: 10, y: 20 } ].each do |pos|
      assert build(:step, workflow: @workflow, canvas_position: pos).valid?, pos.inspect
    end
    [ {}, { "x" => 1 }, { "x" => 1, "y" => 2, "z" => 3 }, { "x" => "1", "y" => 2 }, { "x" => nil, "y" => 2 },
      { "x" => 100_001, "y" => 0 }, { "x" => 0, "y" => -100_001 }, [ 1, 2 ], "1,2" ].each do |pos|
      step = build(:step, workflow: @workflow, canvas_position: pos)
      assert_not step.valid?, pos.inspect
      assert_includes step.errors.full_messages, "Canvas position must be {x, y} numbers"
    end
  end

  test "a canvas position is stored rounded to integers" do
    step = create(:step, workflow: @workflow, canvas_position: { x: 10.6, y: -3.4 })

    assert_equal({ "x" => 11, "y" => -3 }, step.reload.canvas_position)
  end

  test "a budget cap is nil or a whole number of cents from 1 to Budgets::MAX_CENTS" do
    [ nil, 1, 500, Budgets::MAX_CENTS ].each do |cents|
      assert build(:step, workflow: @workflow, budget_cents: cents).valid?, cents.inspect
    end
    [ 0, -1, Budgets::MAX_CENTS + 1, 1.5, Float::INFINITY, Float::NAN, [ 5 ], {}, "", false, "abc", 1.0 ].each do |cents|
      step = build(:step, workflow: @workflow, budget_cents: cents)
      assert_not step.valid?, cents.inspect
      assert step.errors.key?(:budget_cents), cents.inspect
    end
  end

  test "an action step keeps its budget cap and a control step clears it" do
    assert_equal 250, create(:step, workflow: @workflow, budget_cents: 250).reload.budget_cents
    assert_equal 75, build_action(budget_cents: 75).tap(&:valid?).budget_cents

    approval = create(:step, workflow: @workflow, kind: "approval", agent: nil, budget_cents: 100)
    wait = create(:step, workflow: @workflow, kind: "wait", agent: nil, kind_config: { "delay_seconds" => 60 }, budget_cents: 100)
    capped = create(:step, workflow: @workflow, budget_cents: 100)
    capped.update!(kind: "wait", kind_config: { "delay_seconds" => 60 })

    assert_equal [ nil, nil, nil ], [ approval, wait, capped ].map { |s| s.reload.budget_cents }
  end

  test "a composite provenance is nil or exactly {ref, instance, node} and malformed values are refused, never cleared" do
    good = { "ref" => "local/invoice-flow@2", "instance" => "0b6f5a52-3c1e-4c5e-9d3b-6f1c2a7e8d90", "node" => "fetch_invoice" }
    assert build(:step, workflow: @workflow, composite: nil).valid?
    assert build(:step, workflow: @workflow, composite: good).valid?
    assert build(:step, workflow: @workflow, composite: good.symbolize_keys).valid?

    [ {}, good.except("node"), good.merge("extra" => 1), good.merge("ref" => "nope"), good.merge("ref" => "local/x@0"),
      good.merge("instance" => "not-a-uuid"), good.merge("node" => "Fetch"), good.merge("node" => "a" * 65),
      good.merge("node" => 5), [ good ], "local/x@1", "", false, 0 ].each do |bad|
      step = build(:step, workflow: @workflow, composite: bad)
      assert_not step.valid?, bad.inspect
      assert_includes step.errors.full_messages, "Composite must be {ref, instance, node} (a block reference, a UUID and a node name)"
    end
  end

  private

  def linked(step, column)
    StepResourceLink.where(step: step).where.not(column => nil).order(:position).pluck(column)
  end

  test "a $link with an extra key, a lifetime over 7 days or a token inside a longer string is invalid" do
    with_feature(:workflow_action_steps, true, company: @company) do
      [ { "$link" => "{{asset:1}}", "extra" => 1 }, { "$link" => "{{asset:1}}", "ttl_seconds" => 8.days.to_i },
        { "$link" => "see {{asset:1}}" } ].each do |link|
        step = build_action(kind_config: action_config("arguments" => { "query" => link }))

        assert_not step.valid?, link.inspect
        assert_includes step.errors[:kind_config].join, "file link"
      end
      valid = build_action(kind_config: action_config("arguments" => { "query" => { "$link" => "{{asset:1}}", "ttl_seconds" => 3600, "purpose" => "Post" } }))
      assert valid.valid?, valid.errors.full_messages.to_sentence
    end
  end

  test "a $link on a wrapper target is invalid" do
    with_feature(:workflow_action_steps, true, company: @company) do
      tool = create(:tool, scope: @project)
      step = build_action(kind_config: { "target" => "wrapper", "tool_id" => tool.id, "effect" => "write",
                                         "arguments" => { "u" => { "$link" => "{{asset:1}}" } } })

      assert_not step.valid?
      assert_includes step.errors[:kind_config], "a Wrapper action can't take a file link"
    end
  end

  def action_config(overrides = {})
    { "target" => "mcp_tool", "mcp_server_id" => action_server.id, "tool" => "search",
      "arguments" => { "query" => "invoices" }, "effect" => "read" }.merge(overrides)
  end

  def action_server
    @action_server ||= create(:mcp_server, :with_tool_schemas, scope: @project, snapshot_tools: [
      { "name" => "search", "input_schema" => SEARCH_SCHEMA, "annotations" => { "readOnlyHint" => true } },
      { "name" => "delete_invoice", "annotations" => { "destructiveHint" => true } }
    ])
  end

  def approval_step
    create(:step, workflow: @workflow, kind: "approval", agent: nil, kind_config: { "timeout_seconds" => 3600 })
  end

  def build_action(**attrs)
    build(:step, workflow: @workflow, kind: "action", agent: nil, kind_config: action_config, **attrs)
  end
end
