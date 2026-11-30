# frozen_string_literal: true

require "test_helper"

class WorkflowDuplicatorTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @source_project = create(:project, company: @company, owner: @user)
    @project = create(:project, company: @company, owner: @user)

    # Real project-scoped dependency resources referenced by the source workflow.
    # They live in the SOURCE project so duplicating into @project exercises the copy path.
    @agent = create(:agent, scope: @source_project, name: "researcher", title: "Researcher",
                            persona: "You research things.")
    @skill = create(:skill, scope: @source_project)
    @mcp = create(:mcp_server, scope: @source_project, name: "context7")
    @tool = create(:tool, scope: @source_project, name: "my_tool")
    @company_asset = create(:asset, scope: @company)
    @project_asset = create(:asset, scope: @source_project)

    @source = create(:workflow, scope: @source_project, name: "Source WF",
                                config: {
                                  "base_tool_ids" => [ @tool.id ],
                                  "base_skill_ids" => [ @skill.id ],
                                  "base_mcp_server_ids" => [ @mcp.id ]
                                })
    @step1 = create(:step, workflow: @source, position: 1, name: "First",
                           agent_id: @agent.id,
                           tool_ids: [ @tool.id ], skill_ids: [ @skill.id ],
                           mcp_server_ids: [ @mcp.id ], asset_ids: [ @company_asset.id, @project_asset.id ])
    @step2 = create(:step, workflow: @source, position: 2, name: "Second",
                           depends_on_step_ids: [ @step1.id ],
                           preferred_model: "claude-sonnet-4",
                           reasoning_effort: "high",
                           bmad_enabled: true,
                           required_agent_runtime: "claude_code")
    create(:sub_step, step: @step1, name: "Sub 1")
  end

  def web_reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))

  test "duplicates workflow with steps sub_steps and remapped step-graph dependencies" do
    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!

    assert_equal "Project", copy.scope_type
    assert_equal @project.id, copy.scope_id
    assert_equal 2, copy.steps.not_deleted.count

    copied_steps = copy.steps.not_deleted.order(:position).to_a
    assert_equal [ "First", "Second" ], copied_steps.map(&:name)
    assert_equal copied_steps[0].id, copied_steps[1].depends_on_step_ids.first
    assert_equal "claude-sonnet-4", copied_steps[1].preferred_model
    assert_equal "high", copied_steps[1].reasoning_effort
    assert copied_steps[1].bmad_enabled
    assert_equal "claude_code", copied_steps[1].required_agent_runtime
    assert_equal 1, copied_steps[0].sub_steps.active.count
    # assets are not copied (D5): the company's carry over, the source project's cannot be reached
    assert_equal [ @company_asset.id ], copied_steps[0].asset_ids
  end

  test "a duplicated approval step is still an approval with the same config" do
    config = { "timeout_seconds" => 3600, "on_timeout" => "skip" }
    @source.steps.create!(name: "Gate", position: 3, kind: "approval", kind_config: config)

    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!

    gate = copy.steps.not_deleted.find_by!(name: "Gate")
    assert_equal "approval", gate.kind
    assert_equal config.merge({ "allow_edit" => false, "max_revisions" => 0 }), gate.kind_config
    assert_nil gate.agent_id
  end

  test "copies a source-project agent into the target project and remaps agent_id" do
    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!
    new_step = copy.steps.not_deleted.order(:position).first

    refute_equal @agent.id, new_step.agent_id
    new_agent = Agent.find(new_step.agent_id)
    assert_equal "Project", new_agent.scope_type
    assert_equal @project.id, new_agent.scope_id
    assert_equal "researcher", new_agent.name
    assert_equal "Researcher", new_agent.title
    assert_equal "You research things.", new_agent.persona
  end

  test "copies referenced skill, mcp, and tool and remaps step arrays + config" do
    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!
    new_step = copy.steps.not_deleted.order(:position).first

    # Arrays are remapped to new, project-local IDs (and are never nil).
    refute_equal [ @skill.id ], new_step.skill_ids
    refute_equal [ @mcp.id ], new_step.mcp_server_ids
    refute_equal [ @tool.id ], new_step.tool_ids
    assert_equal 1, new_step.skill_ids.size
    assert_equal 1, new_step.mcp_server_ids.size
    assert_equal 1, new_step.tool_ids.size

    assert_equal "Project", Skill.find(new_step.skill_ids.first).scope_type
    assert_equal @project.id, Skill.find(new_step.skill_ids.first).scope_id
    assert_equal @project.id, MCPServer.find(new_step.mcp_server_ids.first).scope_id
    assert_equal @project.id, Tool.find(new_step.tool_ids.first).scope_id

    assert_equal new_step.tool_ids, copy.base_tool_ids
    assert_equal new_step.skill_ids, copy.base_skill_ids
    assert_equal new_step.mcp_server_ids, copy.base_mcp_server_ids
  end

  test "a copied skill keeps what it is: a hand-written one stays manual, a registry one keeps its files" do
    manual = create(:skill, scope: @source_project, origin: :manual, name: "house-style",
                            source: nil, package: nil, content: "---\nname: house-style\n---\n")
    @skill.update!(files: { "SKILL.md" => "# pinned" }, content_hash: "sha256:pinned")
    @step1.update!(skill_ids: [ @skill.id, manual.id ])

    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!
    copied = Skill.where(id: copy.steps.not_deleted.order(:position).first.skill_ids).index_by(&:name)

    assert_predicate copied["house-style"], :manual?
    assert_equal({ "SKILL.md" => "# pinned" }, copied[@skill.name].files)
    assert_equal "sha256:pinned", copied[@skill.name].content_hash
  end

  test "idempotent reuse: two steps sharing an agent produce one project-local agent" do
    create(:step, workflow: @source, position: 3, name: "Third", agent_id: @agent.id)

    assert_difference -> { @project.agents.count }, 1 do
      WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!
    end
  end

  test "idempotent reuse: running the duplicator twice does not create duplicate resources" do
    WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!

    assert_no_difference [ -> { @project.agents.count }, -> { Skill.for_project(@project).count },
                           -> { MCPServer.for_project(@project).count }, -> { Tool.for_project(@project).count } ] do
      WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!
    end
  end

  test "pass-through: platform tool and internal MCP keep original IDs and create no project rows" do
    sys_tool = create(:tool, :system, name: "system_tool")
    internal_mcp = create(:mcp_server, :internal, name: "aixle-internal")

    @step1.update!(agent_id: nil, tool_ids: [ sys_tool.id ], mcp_server_ids: [ internal_mcp.id ])

    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!
    new_step = copy.steps.not_deleted.order(:position).first

    assert_nil new_step.agent_id
    assert_equal [ sys_tool.id ], new_step.tool_ids
    assert_equal [ internal_mcp.id ], new_step.mcp_server_ids
    # Platform/internal resources are passed through by ID, never deep-copied into the project.
    refute MCPServer.for_project(@project).exists?(name: internal_mcp.name)
    refute Tool.for_project(@project).exists?(name: sys_tool.name)
  end

  test "copies binary tool file via Shrine file_data, and text tool file via content" do
    binary_tool = create(:tool, scope: @source_project, name: "binary_tool")
    binary_tool.tool_files.create!(path: "/workspace/bin/tool", file: StringIO.new("\x00\x01BINARY\x02"))
    binary_tool.tool_files.create!(path: "/workspace/readme.txt", content: "hello text")
    @step1.update!(tool_ids: [ binary_tool.id ])

    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!
    new_tool = Tool.find(copy.steps.not_deleted.order(:position).first.tool_ids.first)

    binary_file = new_tool.tool_files.find { |tf| tf.path == "/workspace/bin/tool" }
    text_file = new_tool.tool_files.find { |tf| tf.path == "/workspace/readme.txt" }

    assert binary_file.binary?, "expected copied binary tool file to have a Shrine file attachment"
    assert_equal "\x00\x01BINARY\x02".b, binary_file.file.download.read.b
    assert_equal "hello text", text_file.content
  end

  test "a copied binary tool file is its own object, so deleting the copy leaves the source's bytes" do
    source_tool = create(:tool, scope: @source_project, name: "binary_tool")
    source_file = source_tool.tool_files.create!(path: "/workspace/bin/tool", file: StringIO.new("\x00BIN"))
    @step1.update!(tool_ids: [ source_tool.id ])

    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!
    new_tool = Tool.find(copy.steps.not_deleted.order(:position).first.tool_ids.first)
    copied_file = new_tool.tool_files.sole

    assert_not_equal source_file.file.id, copied_file.file.id
    new_tool.destroy!
    assert_equal "\x00BIN".b, source_file.reload.file.download.read.b
  end

  test "copies requires_integration tool as gated: excluded from pickers until integration active" do
    gated_tool = create(:tool, scope: @source_project, name: "slack_tool", requires_integration: "slack")
    @step1.update!(tool_ids: [ gated_tool.id ])

    duplicator = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer)
    copy = duplicator.duplicate!
    new_tool = Tool.find(copy.steps.not_deleted.order(:position).first.tool_ids.first)

    assert_equal "slack", new_tool.requires_integration
    refute Tool.visible_for_project(@project).exists?(id: new_tool.id)

    create(:integration, provider: :slack, status: :active, company: @company, project: nil, connected_by: @user)
    assert Tool.visible_for_project(@project).exists?(id: new_tool.id)
    assert(duplicator.summary[:needs_setup].any? { |m| m.include?("integration") })
  end

  test "secrets boundary: MCP env/headers copied VERBATIM and no ConfigItem rows created" do
    server = create(:mcp_server, scope: @source_project, name: "secured",
                                 headers: { "Authorization" => "Bearer config_item:API_KEY" },
                                 env: { "BASE_URL" => "https://api.example.com", "MODEL" => "gpt-4o" })
    @step1.update!(mcp_server_ids: [ server.id ])

    duplicator = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer)
    copy = nil
    assert_no_difference -> { ConfigItem.count } do
      copy = duplicator.duplicate!
    end

    new_mcp = MCPServer.find(copy.steps.not_deleted.order(:position).first.mcp_server_ids.first)
    # config_item:NAME reference preserved verbatim
    assert_equal "Bearer config_item:API_KEY", new_mcp.headers["Authorization"]
    # non-config_item literals preserved unchanged (NOT scrubbed)
    assert_equal "https://api.example.com", new_mcp.env["BASE_URL"]
    assert_equal "gpt-4o", new_mcp.env["MODEL"]

    # summary enumerates the config item the workflow relies on
    assert(duplicator.summary[:needs_setup].any? { |m| m.include?("API_KEY") })
    # the standing summary line also states that secrets are not copied
    assert(duplicator.summary[:needs_setup].any? { |m| m.match?(/Secrets.*not copied/i) })
  end

  test "config item attachments resolve by name in the target project" do
    source_item = create(:config_item, :secret, scope: @source_project, name: "STRIPE_KEY")
    target_item = create(:config_item, :secret, scope: @project, name: "STRIPE_KEY")
    @step1.update!(config_item_ids: [ source_item.id ])
    @source.merge_config!("base_config_item_ids" => [ source_item.id ])

    duplicator = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer)
    copy = nil
    assert_no_difference -> { ConfigItem.count } do
      copy = duplicator.duplicate!
    end

    # The target project's OWN item, never the source id — an id carried across
    # would point the copy at another project's vault.
    assert_equal [ target_item.id ], copy.steps.not_deleted.order(:position).first.config_item_ids
    assert_equal [ target_item.id ], copy.base_config_item_ids
  end

  test "a config item missing in the target project is dropped and reported" do
    source_item = create(:config_item, :secret, scope: @source_project, name: "STRIPE_KEY")
    @step1.update!(config_item_ids: [ source_item.id ])

    duplicator = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer)
    copy = duplicator.duplicate!

    assert_empty copy.steps.not_deleted.order(:position).first.config_item_ids
    assert(duplicator.summary[:needs_setup].any? { |m| m.include?("STRIPE_KEY") })
  end

  test "generates unique name when duplicate exists" do
    create(:workflow, scope: @project, name: "Source WF")

    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!

    assert_equal "Source WF (1)", copy.name
  end

  test "uses explicit name when provided" do
    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer, name: "Custom Name").duplicate!

    assert_equal "Custom Name", copy.name
  end

  test "generates unique name when explicit name collides" do
    create(:workflow, scope: @project, name: "Custom Name")

    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer, name: "Custom Name").duplicate!

    assert_equal "Custom Name (1)", copy.name
  end
  # A step id list written before ids were validated may still name another
  # company's MCP server; duplicating must drop it, never clone it (headers and all).
  test "never clones another company's resources named by a step" do
    other_company = create(:company)
    foreign_project = create(:project, company: other_company, owner: create(:user, company: other_company))
    foreign_server = create(:mcp_server, scope: foreign_project, name: "their-server",
                                         headers: { "Authorization" => "Bearer theirs" })
    workflow = create(:workflow, scope: @source_project, name: "Legacy")
    step = create(:step, workflow: workflow)
    StepResourceLink.replace!(step, :mcp_server_id, [ foreign_server.id ])

    copy = WorkflowDuplicator.new(workflow, target_scope: @project, reviewer: web_reviewer, name: "Legacy copy").duplicate!

    assert_not MCPServer.for_project(@project).exists?(name: "their-server")
    assert_equal [], copy.steps.first.mcp_server_ids
  end

  test "references follow the copy; one that cannot becomes its name" do
    @step1.update!(output_asset_specs: [ { "name" => "notes.md" } ])
    @step2.update!(instructions: "Read {{output:#{@step1.id}:notes.md}} after {{step:#{@step1.id}}}, ask {{mcp:#{@mcp.id}}}, " \
                                 "use {{asset:#{@company_asset.id}}} and {{asset:#{@project_asset.id}}}.")

    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!

    first, second = copy.steps.not_deleted.order(:position).to_a
    copied_mcp = @project.mcp_servers.find_by!(name: "context7")
    assert_equal "Read {{output:#{first.id}:notes.md}} after {{step:#{first.id}}}, ask {{mcp:#{copied_mcp.id}}}, " \
                 "use {{asset:#{@company_asset.id}}} and #{@project_asset.name}.", second.instructions
  end

  test "tool, skill and config item references follow the copied rows; config items by name" do
    item = create(:config_item, scope: @source_project, name: "API_URL")
    target_item = create(:config_item, scope: @project, name: "API_URL")
    @step2.update!(instructions: "Run {{tool:#{@tool.id}}} with {{skill:#{@skill.id}}} against {{config_item:#{item.id}}}.")

    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!

    second = copy.steps.not_deleted.find_by!(name: "Second")
    copied_tool = @project.tools.find_by!(name: "my_tool")
    copied_skill = Skill.for_project(@project).find_by!(name: @skill.name)
    assert_equal "Run {{tool:#{copied_tool.id}}} with {{skill:#{copied_skill.id}}} against {{config_item:#{target_item.id}}}.",
                 second.instructions
  end

  test "a config item the target project lacks becomes its name" do
    item = create(:config_item, scope: @source_project, name: "ONLY_HERE")
    @step2.update!(instructions: "Read {{config_item:#{item.id}}}.")

    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!

    assert_equal "Read ONLY_HERE.", copy.steps.not_deleted.find_by!(name: "Second").instructions
  end

  test "a copy inside the same project keeps its asset references" do
    @step2.update!(instructions: "Use {{asset:#{@project_asset.id}}}.")

    copy = WorkflowDuplicator.new(@source, target_scope: @source_project, reviewer: web_reviewer).duplicate!

    assert_equal "Use {{asset:#{@project_asset.id}}}.", copy.steps.not_deleted.find_by!(name: "Second").instructions
  end

  test "an action step keeps its target in the same project and follows the copied server into another" do
    server = create(:mcp_server, :with_tool_schemas, scope: @source_project, name: "billing",
                                 snapshot_tools: [ { "name" => "void", "annotations" => { "destructiveHint" => true } } ])
    wrapper = create(:tool, scope: @source_project, name: "invoice_lines")
    with_feature(:workflow_action_steps, true, company: @company) do
      gate = @source.steps.create!(name: "Gate", position: 3, kind: "approval", kind_config: { "timeout_seconds" => 3600 })
      @source.steps.create!(name: "Void", position: 4, kind: "action", depends_on_step_ids: [ gate.id ],
                            kind_config: { "target" => "mcp_tool", "mcp_server_id" => server.id, "tool" => "void",
                                           "effect" => "irreversible" })
      @source.steps.create!(name: "Lines", position: 5, kind: "action",
                            kind_config: { "target" => "wrapper", "tool_id" => wrapper.id, "effect" => "write" })

      same = WorkflowDuplicator.new(@source, target_scope: @source_project, reviewer: web_reviewer).duplicate!
      other = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!

      assert_equal [ server.id, wrapper.id ], action_targets(same)
      copied_server = MCPServer.for_project(@project).find_by!(name: "billing")
      copied_wrapper = Tool.for_project(@project).find_by!(name: "invoice_lines")
      assert_equal [ copied_server.id, copied_wrapper.id ], action_targets(other)
      void = other.steps.not_deleted.find_by!(name: "Void")
      assert_equal "approval", Step.find(void.depends_on_step_ids.sole).kind
    end
  end

  test "a REST action keeps its operation in the same project" do
    operation = create(:api_operation, api_connector: create(:api_connector, scope: @source_project))
    with_feature(:workflow_action_steps, true, company: @company) do
      @source.steps.create!(name: "Fetch", position: 3, kind: "action",
                            kind_config: { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "read" })

      copy = WorkflowDuplicator.new(@source, target_scope: @source_project, reviewer: web_reviewer).duplicate!

      assert_equal operation.id, copy.steps.not_deleted.find_by!(name: "Fetch").kind_config["api_operation_id"]
    end
  end

  test "a Read a URL secret follows the copy by name when the new project allows the host, and is dropped otherwise" do
    secret = create(:config_item, scope: @source_project, name: "API_KEY", item_type: :secret, value: "sk-live-1234567890")
    @source_project.update!(settings: { "http_allowed_hosts" => [ "api.example.com" ] })
    with_feature(:workflow_action_steps, true, company: @company) do
      @source.steps.create!(name: "Read", position: 3, kind: "action",
                            kind_config: { "target" => "http_request", "secret_id" => secret.id, "secret_prefix" => "Bearer ",
                                           "arguments" => { "url" => "https://api.example.com/v1" } })
      secret_of = ->(copy) { copy.steps.not_deleted.find_by!(name: "Read").kind_config["secret_id"] }

      same = WorkflowDuplicator.new(@source, target_scope: @source_project, reviewer: web_reviewer).duplicate!
      assert_equal secret.id, secret_of.call(same)

      assert_nil secret_of.call(WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!),
                 "no secret of that name there"

      mine = create(:config_item, scope: @project, name: "API_KEY", item_type: :secret, value: "sk-live-0987654321")
      assert_nil secret_of.call(WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!),
                 "the host is not allowed there"

      duplicator = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer)
      duplicator.duplicate!
      assert(duplicator.summary[:needs_setup].any? { |m| m.include?("API_KEY") }, "the dropped secret is reported")

      @project.update!(settings: { "http_allowed_hosts" => [ "api.example.com" ] })
      assert_equal mine.id, secret_of.call(WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!)
    end
  end

  test "a workflow whose irreversible action lost its approval can't be duplicated" do
    server = create(:mcp_server, :with_tool_schemas, scope: @source_project, snapshot_tools: [ { "name" => "void" } ])
    with_feature(:workflow_action_steps, true, company: @company) do
      action = @source.steps.create!(name: "Void", position: 3, kind: "action",
                                     kind_config: { "target" => "mcp_tool", "mcp_server_id" => server.id, "tool" => "void",
                                                    "effect" => "write" })
      action.update_column(:kind_config, action.kind_config.merge("effect" => "irreversible"))

      error = assert_raises(ActiveRecord::RecordInvalid) do
        WorkflowDuplicator.new(@source, target_scope: @source_project, reviewer: web_reviewer).duplicate!
      end
      assert_includes error.record.errors[:base], "An irreversible action must run after an approval step that stops the run when no one approves."
      assert_equal 1, @source_project.workflows.count
    end
  end

  test "a duplicated step keeps its canvas position and an unplaced one stays unplaced" do
    @step1.update!(canvas_position: { x: 30, y: 40 })

    copied = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!.steps.not_deleted.order(:position).to_a

    assert_equal({ "x" => 30, "y" => 40 }, copied[0].canvas_position)
    assert_nil copied[1].canvas_position
  end

  test "a duplicate keeps the workflow's and each step's budget cap" do
    @source.update!(budget_cents: 1200)
    @step1.update!(budget_cents: 300)

    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!
    copied = copy.steps.not_deleted.order(:position).to_a

    assert_equal 1200, copy.budget_cents
    assert_equal 300, copied[0].budget_cents
    assert_nil copied[1].budget_cents
  end

  test "a duplicate within the project keeps the composite provenance and one into another project strips it" do
    provenance = { "ref" => "local/flow@1", "instance" => "0b6f5a52-3c1e-4c5e-9d3b-6f1c2a7e8d90", "node" => "build" }
    @step1.update!(composite: provenance)

    same = WorkflowDuplicator.new(@source, target_scope: @source_project, reviewer: web_reviewer).duplicate!.steps.not_deleted.order(:position).to_a
    assert_equal provenance, same[0].composite
    assert_nil same[1].composite

    other = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!.steps.not_deleted.order(:position).to_a
    assert_nil other[0].composite
  end

  test "each copy a duplicator makes gets its own block instance ids" do
    @step1.update!(composite: { "ref" => "aixle/kpi-narrative@1", "instance" => "0b6f5a52-3c1e-4c5e-9d3b-6f1c2a7e8d90", "node" => "write" })
    duplicator = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer)

    instances = 2.times.map { duplicator.duplicate!.steps.not_deleted.order(:position).first.composite["instance"] }

    assert_equal 2, instances.uniq.size
  end

  test "a web copy into another project is a server reviewed by the person who copied, switched on as in the source" do
    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!

    server = MCPServer.find(copy.base_mcp_server_ids.sole)
    assert_not_equal @mcp.id, server.id
    assert_equal [ "web", @user.id, @user.id, true ], [ server.origin, server.created_by_id, server.reviewed_by_id, server.enabled ]
  end

  test "a web copy leaves a server nobody reviewed behind" do
    @mcp.update_columns(reviewed_at: nil, enabled: false, origin: "mcp")

    copy = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer).duplicate!

    assert_equal [], copy.base_mcp_server_ids
    assert_empty @project.mcp_servers
  end

  test "a tool's copy into another project proposes the server: off, waiting, audited, and the summary says so" do
    proposal = { user: @user, origin: "builder", session: nil }
    duplicator = WorkflowDuplicator.new(@source, target_scope: @project, proposal: proposal)

    copy = duplicator.duplicate!

    server = MCPServer.find(copy.base_mcp_server_ids.sole)
    assert_equal [ "builder", false, false ], [ server.origin, server.enabled, server.reviewed? ]
    assert_equal 1, Audit.where(auditable: server, action: "authoring.proposed").count
    assert(duplicator.summary[:needs_setup].any? { |message| message.include?("approves them") && message.include?(server.name) })
  end

  test "a copy into another project without a door is refused and writes nothing" do
    assert_no_difference -> { [ Workflow.count, MCPServer.count ].sum } do
      assert_raises(ArgumentError) { WorkflowDuplicator.new(@source, target_scope: @project).duplicate! }
    end
  end

  test "a copy within the project reuses its server and needs no door" do
    copy = WorkflowDuplicator.new(@source, target_scope: @source_project).duplicate!

    assert_equal [ @mcp.id ], copy.base_mcp_server_ids
  end

  test "a copy inside the same project keeps its AWS roles" do
    role = attach_aws_oidc_role

    copy = WorkflowDuplicator.new(@source, target_scope: @source_project).duplicate!

    assert_equal [ role.id ], copy.base_aws_oidc_role_ids
    assert_equal [ role.id ], copy.steps.not_deleted.find_by!(name: "First").aws_oidc_role_ids
  end

  test "a copy into another project drops AWS roles, even one named the same there, and reports them" do
    attach_aws_oidc_role
    create(:aws_oidc_role, name: "prod-diag", integration: create(:integration, :aws_oidc, company: @company, project: @project))

    duplicator = WorkflowDuplicator.new(@source, target_scope: @project, reviewer: web_reviewer)
    copy = duplicator.duplicate!

    assert_empty copy.base_aws_oidc_role_ids
    assert_empty copy.steps.not_deleted.find_by!(name: "First").aws_oidc_role_ids
    assert(duplicator.summary[:needs_setup].any? { |m| m.match?(/AWS roles are not copied.*prod-diag/) })
  end

  private

  def action_targets(workflow)
    workflow.steps.not_deleted.where(kind: "action").reorder(:position).map do |step|
      step.kind_config["mcp_server_id"] || step.kind_config["tool_id"]
    end
  end

  def attach_aws_oidc_role
    integration = create(:integration, :aws_oidc, company: @company, project: @source_project)
    create(:aws_oidc_role, name: "prod-diag", integration: integration).tap do |role|
      @step1.update!(aws_oidc_role_ids: [ role.id ])
      @source.merge_config!("base_aws_oidc_role_ids" => [ role.id ])
    end
  end
end

class WorkflowDuplicatorCanvasTest < ActiveSupport::TestCase
  include CanvasTemplateHelper

  setup do
    @scenario = WorkflowCanvasScenario.new.build
    @canvas = build_canvas_workflow(@scenario)
    @workflow = @canvas.workflow
    # A REST operation belongs to its project's connector and cannot follow a copy to another project.
    @canvas.ga4.update_columns(kind_config: { "target" => "transform", "effect" => "read", "output_name" => "ga4.txt", "output_format" => "text",
                                              "expression" => "`1`", "arguments" => {} })
    @canvas.kpis.update_columns(kind_config: @canvas.kpis.kind_config.merge("arguments" => { "report" => "{{output:#{@canvas.ga4.id}:ga4.txt}}" }))
    @other_project = create(:project, company: @scenario.company, owner: @scenario.user)
  end

  def web_reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @scenario.user))

  def duplicate(target = @other_project)
    @duplicator = WorkflowDuplicator.new(@workflow, target_scope: target, reviewer: web_reviewer)
    @duplicator.duplicate!
  end

  test "a cross-project copy keeps the wiring when the block exists there" do
    copy = duplicate
    write, review, kpis = [ "Write the KPI narrative", "Review", "KPIs" ].map { |name| copy.steps.not_deleted.find_by!(name: name) }
    source_write = @workflow.steps.not_deleted.find_by!(name: "Write the KPI narrative")

    assert_equal CanvasTemplateHelper::CANVAS_BLOCK, write.composite["ref"]
    assert_not_equal source_write.composite["instance"], write.composite["instance"]
    assert_equal kpis.id, write.port_bindings.dig("metrics", "output", "step")
    assert_equal write.port_bindings, review.port_bindings
    assert_equal write.composite["instance"], review.composite["instance"]
    assert_equal [ true, false ], [ review.kind_config.key?("notify"), review.kind_config["notify"] ]
  end

  test "each copy gets its own instance ids" do
    first = duplicate.steps.not_deleted.find_by!(name: "Write the KPI narrative").composite["instance"]
    second = duplicate.steps.not_deleted.find_by!(name: "Write the KPI narrative").composite["instance"]

    assert_not_equal first, second
  end

  test "a copy inside the project keeps the stored instance" do
    copy = duplicate(@scenario.project)

    assert_equal @workflow.steps.not_deleted.find_by!(name: "Write the KPI narrative").composite, copy.steps.not_deleted.find_by!(name: "Write the KPI narrative").composite
  end

  test "a block the other project lacks falls back to text" do
    scenario = WorkflowCanvasScenario.new.build
    instance = scenario.insert_block(scenario.stamp_count_block, at: { "x" => 0, "y" => 0 },
                                                                  bindings: { "count" => "7", "title" => "Q3", "notes" => "none" })
    target = create(:project, company: scenario.company, owner: scenario.user)
    members = scenario.members(instance)
    assert members.any? { |step| step.port_bindings.present? }

    copy = WorkflowDuplicator.new(scenario.workflow, target_scope: target, reviewer: Authoring::Review.web_reviewer(user_session: UserSession.start!(user: scenario.user))).duplicate!

    copied = copy.steps.not_deleted.where(name: members.map(&:name))
    assert_equal members.size, copied.size
    assert(copied.all? { |step| step.composite.nil? && step.port_bindings.nil? })
    assert(copied.none? { |step| step.instructions.to_s.include?("{{port:") })
    assert(copied.any? { |step| step.instructions.to_s.include?("Count 7 for Q3 with none") })
  end

  test "a project block the other project has too is kept" do
    scenario = WorkflowCanvasScenario.new.build
    scenario.insert_block(scenario.stamp_count_block, at: { "x" => 0, "y" => 0 }, bindings: { "count" => "7", "title" => "Q3", "notes" => "none" })
    target = create(:project, company: scenario.company, owner: scenario.user)
    scenario.stamp_composite(JSON.parse(ModuleDefinition.for_project(scenario.project).find_by!(slug: "count-report").manifest.to_json), project: target)

    copy = WorkflowDuplicator.new(scenario.workflow, target_scope: target, reviewer: Authoring::Review.web_reviewer(user_session: UserSession.start!(user: scenario.user))).duplicate!

    kept = copy.steps.not_deleted.find_by!(name: "Write the count report")
    assert_equal "local/count-report@1", kept.composite["ref"]
    assert_equal({ "literal" => "7" }, kept.port_bindings["count"])
  end

  test "reviewers are dropped with a note" do
    copy = duplicate

    assert_nil copy.steps.not_deleted.find_by!(name: "Review").kind_config["reviewers"]
    assert_includes @duplicator.summary[:needs_setup],
                    "Choose reviewers for Review in each approval's settings; until then the person who starts the run or a company admin decides."
  end

  test "a copy inside the project keeps the reviewers" do
    copy = duplicate(@scenario.project)

    assert_equal @canvas.review.kind_config["reviewers"], copy.steps.not_deleted.find_by!(name: "Review").kind_config["reviewers"]
    assert(@duplicator.summary.nil? || @duplicator.summary[:needs_setup].none? { |message| message.start_with?("Choose reviewers") })
  end

  test "an approval without reviewers adds no note" do
    @canvas.review.update_columns(kind_config: @canvas.review.kind_config.except("reviewers"))
    duplicate

    assert(@duplicator.summary[:needs_setup].none? { |message| message.start_with?("Choose reviewers") })
  end
end
