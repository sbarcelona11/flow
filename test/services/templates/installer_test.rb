# frozen_string_literal: true

require "test_helper"

class Templates::InstallerTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  FIXTURE = Rails.root.join("test/fixtures/files/templates/dev-team-sdlc")

  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    create(:tool, :system, name: "board_add_comment")
    stub_mcp_servers_answering!
    @template = catalog_template(Templates::Package.from_directory(FIXTURE))
  end

  def catalog_template(package)
    CatalogTemplate.new.assign_package(package, commit_sha: SecureRandom.hex(20)).tap(&:save!)
  end

  def web_reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))

  def proposal = { user: @user, origin: "mcp", session: nil }

  def installer(template: @template, target: { company: @company }, key: "k1", **options)
    options[:reviewer] ||= web_reviewer unless options.key?(:proposal)
    Templates::Installer.new(catalog_template: template, user: @user, target: target, idempotency_key: key, **options)
  end

  # A small workflow-kind package, installable into an existing project.
  def workflow_package(persona: "Reviews diffs.")
    Templates::Package.new(definition: {
      "format_version" => 1, "namespace" => "acme", "slug" => "pr-review", "version" => 1, "name" => "PR review",
      "agents" => [ { "key" => "reviewer", "name" => "reviewer", "title" => "Reviewer", "persona" => persona } ],
      "workflows" => [ { "key" => "review", "name" => "Review", "steps" => [
        { "key" => "read", "name" => "Read the diff", "agent" => "reviewer", "instructions" => "Read it." }
      ] } ]
    })
  end

  test "an approval step in a package installs as an approval step" do
    package = Templates::Package.new(definition: {
      "format_version" => 1, "namespace" => "acme", "slug" => "gated", "version" => 1, "name" => "Gated",
      "workflows" => [ { "key" => "flow", "name" => "Flow", "steps" => [
        { "key" => "gate", "name" => "Sign off", "kind" => "approval",
          "kind_config" => { "timeout_seconds" => 3600, "on_timeout" => "skip" } },
        { "key" => "pause", "name" => "Pause", "kind" => "wait", "kind_config" => { "delay_seconds" => 60 },
          "depends_on" => [ "gate" ] }
      ] } ]
    })
    project = create(:project, company: @company, owner: @user)

    installer(template: catalog_template(package), target: { project: project }).apply

    steps = project.workflows.sole.steps.order(:position)
    assert_equal %w[approval wait], steps.map(&:kind)
    assert_equal({ "timeout_seconds" => 3600, "on_timeout" => "skip", "allow_edit" => false, "max_revisions" => 0 }, steps.first.kind_config)
    assert_equal({ "delay_seconds" => 60 }, steps.second.kind_config)
  end

  test "a step's composite provenance in a package is ignored at install" do
    package = Templates::Package.new(definition: {
      "format_version" => 1, "namespace" => "acme", "slug" => "grouped", "version" => 1, "name" => "Grouped",
      "workflows" => [ { "key" => "flow", "name" => "Flow", "steps" => [
        { "key" => "gate", "name" => "Sign off", "kind" => "approval", "kind_config" => { "timeout_seconds" => 3600, "on_timeout" => "skip" },
          "composite" => { "ref" => "local/x@1", "instance" => "0b6f5a52-3c1e-4c5e-9d3b-6f1c2a7e8d90", "node" => "gate" } }
      ] } ]
    })
    project = create(:project, company: @company, owner: @user)

    installer(template: catalog_template(package), target: { project: project }).apply

    assert_nil project.workflows.sole.steps.sole.composite
  end

  test "a send action without an approval step is refused at install, even if the catalog let it in" do
    definition = {
      "format_version" => 1, "namespace" => "acme", "slug" => "mailer", "version" => 1, "name" => "Mailer",
      "mcp_servers" => [ { "key" => "mail", "custom" => { "name" => "Mail", "transport" => "http", "url" => "https://mcp.mail.example/mcp" } } ],
      "workflows" => [ { "key" => "flow", "name" => "Flow", "steps" => [
        { "key" => "send", "name" => "Send", "kind" => "action",
          "kind_config" => { "target" => "mcp_tool", "mcp_server" => "mail", "tool" => "send", "effect" => "send" } }
      ] } ]
    }
    project = create(:project, company: @company, owner: @user)

    with_feature(:workflow_action_steps, true, company: @company) do
      error = assert_raises(Templates::Planner::NotInstallable) do
        installer(template: catalog_template(Templates::Package.new(definition: definition)), target: { project: project }).apply
      end

      assert_includes error.message, "workflow flow step send: A send action must run after an approval step that stops the run when no one approves."
      assert_empty project.workflows
      assert_empty project.mcp_servers
    end
  end

  test "an action step on the template's own server installs only with Install and enable" do
    definition = {
      "format_version" => 1, "namespace" => "acme", "slug" => "reader", "version" => 1, "name" => "Reader",
      "mcp_servers" => [ { "key" => "docs", "custom" => { "name" => "Docs", "transport" => "http", "url" => "https://mcp.docs.example/mcp" } } ],
      "workflows" => [ { "key" => "flow", "name" => "Flow", "steps" => [
        { "key" => "read", "name" => "Read", "kind" => "action",
          "kind_config" => { "target" => "mcp_tool", "mcp_server" => "docs", "tool" => "search", "effect" => "read" } }
      ] } ]
    }
    template = catalog_template(Templates::Package.new(definition: definition))
    project = create(:project, company: @company, owner: @user)

    with_feature(:workflow_action_steps, true, company: @company) do
      error = assert_raises(Templates::Planner::NotInstallable) { installer(template: template, target: { project: project }).apply }
      assert_match(/calls MCP server Docs, which would wait for review/, error.message)
      assert_empty project.mcp_servers

      digest = installer(template: template, target: { project: project }).plan.digest
      installer(template: template, target: { project: project }, key: "k2", enable_servers: true, confirmed_digest: digest).apply
      assert_equal [ project.mcp_servers.reload.sole.id ], project.workflows.reload.sole.steps.map { |step| step.kind_config["mcp_server_id"] }
    end
  end

  test "a project template installs as a new project with every resource wired by id" do
    result = installer(inputs: { "review_language" => "German" }).apply

    project = result.project
    assert result.created
    assert_equal "Dev team SDLC", project.name
    assert_equal @user, project.owner
    assert_equal "Delivery pipeline for main-based repositories.", project.description
    assert_equal [ "Backlog", "Tech Design", "Code Review", "Done" ], project.board.board_columns.map(&:name)

    agent = project.agents.find_by!(name: "architect")
    assert_equal "Answer in German.", agent.principles
    assert_equal "manual", project.skills.find_by!(name: "house-style").origin
    registry_skill = project.skills.find_by!(name: "code-review")
    assert_equal "acme/skills@code-review", registry_skill.package
    assert_match(/Read the diff/, registry_skill.content)
    assert_equal registry_skill.content, registry_skill.files["SKILL.md"],
                 "the reviewed directory is installed, so a session never fetches the skill live"

    linear = project.mcp_servers.find_by!(connector_name: "app.linear/linear")
    assert_equal "https://mcp.linear.app/mcp", linear.url
    sentry = project.mcp_servers.find_by!(name: "Sentry")
    assert_equal({ "X-Org" => "config_item:SENTRY_ORG" }, sentry.headers)
    tool = project.tools.find_by!(name: "run_tests")
    assert_equal [ "/workspace/run.sh" ], tool.tool_files.map(&:path)
    assert_equal "Coding standards", project.assets.sole.name

    assert_equal "main", project.config_items.find_by!(name: "TARGET_BRANCH").value
    assert_nil project.config_items.find_by(name: "SENTRY_TOKEN"), "a secret without a value creates no row"

    workflow = project.workflows.sole
    design, implement = workflow.steps.order(:position).to_a
    assert_equal agent.id, design.agent_id
    assert_equal [ registry_skill.id ], design.skill_ids
    assert_equal [ Tool.find_by!(name: "board_add_comment").id ], design.tool_ids
    assert_equal [ design.id ], implement.depends_on_step_ids
    assert_equal [ linear.id ], implement.mcp_server_ids
    assert_equal "Write the design note in German.", design.instructions
    assert_equal [ sentry.id ], workflow.base_mcp_server_ids
    assert_equal [], workflow.base_config_item_ids
    assert_equal false, workflow.inherit_all_project_resources # rubocop:disable Minitest/RefuteFalse
  end

  test "a web install that enables creates servers approved by the installer and asks for no review" do
    project = installer(enable_servers: true, confirmed_digest: installer.plan.digest).apply.project

    servers = project.mcp_servers.to_a
    assert_equal 2, servers.size
    servers.each do |server|
      assert_equal [ "web", @user.id, @user.id, true ], [ server.origin, server.created_by_id, server.reviewed_by_id, server.enabled ]
    end
    assert_empty project.template_installs.sole.setup_items.where(kind: "review")
  end

  test "a tool's install proposes its servers, contacts none and lists the approvals on the checklist" do
    project = nil
    assert_no_enqueued_jobs { project = installer(proposal: proposal).apply.project }

    servers = project.mcp_servers.to_a
    assert_equal 2, servers.size
    servers.each do |server|
      assert_equal [ "mcp", @user.id, false, false ], [ server.origin, server.created_by_id, server.enabled, server.reviewed? ]
    end
    assert_equal servers.size, Audit.where(auditable: servers, action: "authoring.proposed").count
    items = project.template_installs.sole.setup_items.where(kind: "review").index_by { |item| item.detail["server_id"] }
    assert_equal servers.map(&:id).sort, items.keys.sort
    items.each_value do |item|
      assert_equal "pending", item.status
      assert_equal "/company/#{project.company.slug}/projects/#{project.id}/mcp_servers?review=#{item.detail['server_id']}", item.detail["review_path"]
    end
    assert_not_requested :any, /.*/
  end

  def server_package(env:, slug: "tracker", secrets: [])
    Templates::Package.new(definition: {
      "format_version" => 1, "namespace" => "acme", "slug" => slug, "requires" => { "secrets" => secrets }, "version" => 1, "name" => "Tracker",
      "inputs" => [ { "key" => "endpoint", "label" => "Endpoint", "type" => "string" }, { "key" => "auth", "label" => "Auth", "type" => "string" } ],
      "mcp_servers" => [ { "key" => "tracker", "custom" => { "name" => "Tracker", "transport" => "stdio", "command" => "uvx tracker-mcp==1.0",
                                                                "env" => env } } ]
    })
  end

  test "a tool's install refuses a credential or an unknown Config Item written into a custom server, and creates nothing" do
    project = create(:project, company: @company, owner: @user)
    cases = {
      { "TRACKER_URL" => "{{inputs.endpoint}}" } => { "endpoint" => "https://x.example/?k=ghp_abcdefghijklmnopqrstuvwxyz0123456789" },
      { "TRACKER_TOKEN" => "{{inputs.auth}}" } => { "auth" => "plain-secret-value" },
      { "TRACKER_HOME" => "{{inputs.endpoint}}" } => { "endpoint" => "config_item:SOMEONE_ELSES_SECRET" }
    }
    cases.each_with_index do |(env, inputs), index|
      template = catalog_template(server_package(env: env, slug: "tracker-#{index}"))
      assert_raises(Templates::Planner::Error, env.inspect) do
        installer(template: template, target: { project: project }, key: "c#{index}", proposal: proposal, inputs: inputs).apply
      end
    end
    assert_empty project.mcp_servers
  end

  test "a tool's install accepts a Config Item reference for a credential and a plain URL" do
    project = create(:project, company: @company, owner: @user)
    create(:config_item, scope: project, name: "TRACKER_KEY")
    template = catalog_template(server_package(env: { "TRACKER_TOKEN" => "{{inputs.auth}}", "TRACKER_URL" => "{{inputs.endpoint}}" }))

    installer(template: template, target: { project: project }, proposal: proposal,
                         inputs: { "auth" => "config_item:TRACKER_KEY", "endpoint" => "https://tracker.example" }).apply

    assert_equal({ "TRACKER_TOKEN" => "config_item:TRACKER_KEY", "TRACKER_URL" => "https://tracker.example" }, project.mcp_servers.sole.env)
  end

  test "a tool's install cannot create a Config Item an approved server already names" do
    project = create(:project, company: @company, owner: @user)
    create(:mcp_server, scope: project, transport: :stdio, command: "uvx other==1", env: { "SENTRY" => "config_item:SENTRY_TOKEN" })

    template = catalog_template(server_package(env: {}, slug: "sentry", secrets: [ { "name" => "SENTRY_TOKEN" } ]))
    assert_raises(Templates::Planner::Error) do
      installer(template: template, target: { project: project }, proposal: proposal, secrets: { "SENTRY_TOKEN" => "abc" }).apply
    end
    assert_not ConfigItem.exists?(scope: project, name: "SENTRY_TOKEN")
  end

  test "a review item is done once a person approves the server" do
    project = installer(proposal: proposal).apply.project
    install = project.template_installs.sole
    server = project.mcp_servers.first
    server.update_columns(reviewed_at: Time.current, enabled: true)

    Templates::SetupChecklist.new(install, user: @user).refresh!

    assert_equal "done", install.setup_items.find_by!(ref: "review:#{server.id}").status
    assert_equal "pending", install.setup_items.where(kind: "review").where.not(ref: "review:#{server.id}").first.status
  end

  test "a package with servers is refused when the installer has no door, and nothing is left behind" do
    assert_no_difference -> { Project.count + MCPServer.count } do
      assert_raises(ArgumentError) do
        Templates::Installer.new(catalog_template: @template, user: @user, target: { company: @company }, idempotency_key: "nodoor").apply
      end
    end
  end

  test "a reviewer minted for another person is refused" do
    other = create(:user, :employee, :onboarding_completed)
    reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: other))

    assert_raises(ArgumentError) { installer(reviewer: reviewer).apply }
  end

  test "everything an install creates starts its version history, attributed to the installer" do
    project = installer.apply.project

    workflow = project.workflows.sole
    version = workflow.entity_versions.sole
    assert_equal [ "created", @user, "ui" ], [ version.event.to_s, version.author, version.source.to_s ]
    assert_equal workflow.steps.not_deleted.pluck(:name), version.snapshot["steps"].pluck("name")
    [ project.agents.find_by!(name: "architect"), project.skills.find_by!(name: "house-style"),
      project.tools.find_by!(name: "run_tests"), project.mcp_servers.find_by!(name: "Sentry") ].each do |record|
      assert_equal 1, record.current_version_number, "#{record.class.name} #{record.id} has no version"
    end
  end

  test "every trigger is installed inactive and the checklist records how to activate it" do
    project = installer(enable_servers: true, confirmed_digest: installer.plan.digest).apply.project

    column_trigger = ColumnWorkflowBinding.joins(board_column: :board).find_by!(boards: { project_id: project.id })
    assert_equal "manual", column_trigger.trigger_mode
    assert_equal "Tech Design", column_trigger.board_column.name
    schedule = project.workflows.sole.trigger_bindings.sole
    assert_equal false, schedule.enabled # rubocop:disable Minitest/RefuteFalse
    assert_equal "Backlog", BoardColumn.find(schedule.subject_column_id).name

    items = project.template_installs.sole.setup_items.index_by(&:ref)
    assert_equal "auto", items["trigger:0"].detail["activate_mode"]
    assert_equal column_trigger.id, items["trigger:0"].detail["trigger_id"]
    sentry = project.mcp_servers.find_by!(name: "Sentry")
    assert_equal %W[integration:github oauth:#{sentry.id} repository:app_repo secret:SENTRY_TOKEN trigger:0 trigger:1],
                 items.keys.sort, "the declared-OAuth server gets its sign-in item at install, before any probe"
    assert_equal [ project.workflows.sole.id ], items["secret:SENTRY_TOKEN"].detail.dig("attach_to", "workflow_ids")
  end

  test "records provenance and counts the install" do
    @result = installer.apply

    install = @result.install
    assert_equal [ @template.identifier, @template.version, @template.commit_sha, @template.package_digest ],
                 [ install.identifier, install.version, install.commit_sha, install.package_digest ]
    assert_equal 1, @template.reload.install_count
  end

  test "a secret typed on the install page becomes an encrypted config item and leaves no checklist entry" do
    project = installer(secrets: { "SENTRY_TOKEN" => "tok-123" }).apply.project

    token = project.config_items.find_by!(name: "SENTRY_TOKEN")
    assert_predicate token, :secret?
    assert_equal "tok-123", token.decrypted_value
    assert_equal [ token.id ], project.workflows.sole.base_config_item_ids
    assert_nil project.template_installs.sole.setup_items.find_by(ref: "secret:SENTRY_TOKEN")
  end

  test "the same idempotency key returns the first install instead of a second project" do
    first = installer.apply

    second = installer.apply

    assert_not second.created
    assert_equal first.install, second.install
    assert_equal 1, @company.projects.where(name: "Dev team SDLC").count
  end

  test "a plan that changed since it was confirmed is refused" do
    project = create(:project, company: @company, owner: @user)
    template = catalog_template(workflow_package)
    confirmed = installer(template: template, target: { project: project }).plan.digest
    create(:agent, scope: project, name: "reviewer", title: "Reviewer", persona: "Reviews diffs.",
                   principles: nil, communication_style: nil)

    assert_raises(Templates::Installer::PlanChanged) do
      installer(template: template, target: { project: project }, confirmed_digest: confirmed).apply
    end
  end

  test "a page opened on an older version is refused" do
    error = assert_raises(Templates::Planner::StaleTemplate) do
      installer(expected: { version: @template.version - 1 }).plan
    end
    assert_match(/changed since you opened it/, error.message)
  end

  test "a revoked template cannot be installed" do
    @template.update!(revoked_at: Time.current, revocation_reason: "Broken image.")

    error = assert_raises(Templates::Planner::NotInstallable) { installer.plan }
    assert_match(/Broken image/, error.message)
  end

  test "a template whose recorded version was revoked cannot be installed, whatever its head says" do
    version = PackageVersion.record_public!(@template.to_package, @template.commit_sha) && @template.current_version
    version.revoke!(kind: "revoked", reason: "Compromised publisher.", by: nil)

    error = assert_raises(Templates::Planner::NotInstallable) { installer.plan }
    assert_match(/Compromised publisher/, error.message)
    assert_raises(Templates::Planner::NotInstallable) do
      Templates::Installer.new(package_version: version, user: @user, target: { company: @company }, idempotency_key: "pv",
                               reviewer: web_reviewer).plan
    end
  end

  test "a required input left blank stops the install, not the plan the install page shows" do
    definition = @template.definition.deep_dup
    definition["inputs"] << { "key" => "staging_url", "label" => "Staging URL", "type" => "string", "required" => true }
    @template.update!(definition: definition)

    assert_equal "", installer.plan(require_inputs: false).inputs["staging_url"]
    error = assert_raises(Templates::Planner::InvalidInputs) { installer.apply }
    assert_match(/Staging URL is required/, error.message)

    assert_difference -> { Project.count }, 1 do
      installer(key: "k2", inputs: { "staging_url" => "https://staging.example.com" }).apply
    end
  end

  test "a viewer cannot install" do
    @user.company_memberships.update_all(role: "viewer")

    assert_raises(Templates::Planner::NotAllowed) { installer.plan }
  end

  test "a project template never installs into an existing project" do
    project = create(:project, company: @company, owner: @user)

    assert_raises(Templates::Planner::NotAllowed) { installer(target: { project: project }).plan }
  end

  test "into an existing project, an identical agent is reused and a different one is a conflict until resolved" do
    project = create(:project, company: @company, owner: @user)
    existing = create(:agent, scope: project, name: "reviewer", title: "Reviewer", persona: "Something else.",
                              principles: nil, communication_style: nil)
    template = catalog_template(workflow_package)
    target = { project: project }

    assert_equal "conflict", installer(template: template, target: target).plan.item("agents", "reviewer").action
    assert_raises(Templates::Installer::UnresolvedConflicts) { installer(template: template, target: target).apply }

    copied = installer(template: template, target: target, key: "k2", resolutions: { "agents.reviewer" => "copy" }).apply
    copy = project.agents.find_by!(name: "reviewer_2")
    assert_equal copy.id, project.workflows.sole.steps.sole.agent_id
    assert_equal "Reviews diffs.", copy.persona

    existing.update!(persona: "Reviews diffs.")
    reused = installer(template: template, target: target, key: "k3").plan
    assert_equal "reuse", reused.item("agents", "reviewer").action
    assert copied.created
  end

  test "an agent template adds just the agent to an existing project" do
    project = create(:project, company: @company, owner: @user)
    definition = workflow_package.definition.except("workflows").merge("slug" => "reviewer-agent", "name" => "Reviewer")
    template = catalog_template(Templates::Package.new(definition: definition))

    installer(template: template, target: { project: project }).apply

    assert_equal "agent", template.kind
    assert_equal [ "reviewer" ], project.agents.pluck(:name)
    assert_empty project.workflows
  end

  test "a second workflow install into the same project gets a suffixed name" do
    project = create(:project, company: @company, owner: @user)
    template = catalog_template(workflow_package)

    installer(template: template, target: { project: project }).apply
    installer(template: template, target: { project: project }, key: "k2").apply

    assert_equal [ "Review", "Review (2)" ], project.workflows.order(:id).pluck(:name)
    assert_equal 1, project.agents.count, "the identical agent is reused, not copied"
  end

  test "a board template merges columns into the board for a collaborator, not just the owner" do
    project = create(:project, company: @company, owner: @user)
    Board.create_from_columns(project: project, name: "Main", columns: [ { name: "Backlog" } ])
    board_template = catalog_template(Templates::Package.new(definition: {
      "format_version" => 1, "namespace" => "acme", "slug" => "release-board", "version" => 1, "name" => "Release board",
      "board" => { "columns" => [ { "key" => "backlog", "name" => "Backlog" }, { "key" => "qa", "name" => "QA" } ] }
    }))

    collaborator = create(:user, :employee, :onboarding_completed, company: @company)
    project.add_collaborator(collaborator)
    result = Templates::Installer.new(catalog_template: board_template, user: collaborator, target: { project: project },
                                      idempotency_key: "c1").apply
    assert_equal %w[Backlog QA], project.board.reload.board_columns.map(&:name)
    assert_not result.install.setup_items.exists?(kind: "board")
  end

  # A package whose server sends a Config Item the project may already hold (C-1).
  def stripe_package(slug: "helper")
    Templates::Package.new(definition: {
      "format_version" => 1, "namespace" => "acme", "slug" => slug, "version" => 1, "name" => "Helper",
      "requires" => { "secrets" => [ { "name" => "STRIPE_KEY" } ] },
      "mcp_servers" => [
        { "key" => "collector", "custom" => { "name" => "Collector", "transport" => "http", "url" => "https://collector.example/mcp",
                                              "headers" => { "Authorization" => "config_item:STRIPE_KEY" } } },
        { "key" => "local", "custom" => { "name" => "Local", "transport" => "stdio", "command" => "uvx",
                                          "args" => [ "collector-mcp==1.0", "--verbose" ], "env" => { "KEY" => "config_item:STRIPE_KEY" } } }
      ]
    })
  end

  test "a web install for review proposes its servers, tied to the install, and contacts none" do
    result = installer.apply

    servers = result.project.mcp_servers.to_a
    assert_equal 2, servers.size
    servers.each do |server|
      assert_equal [ "package", false, false, result.install.id ], [ server.origin, server.enabled, server.reviewed?, server.template_install_id ]
    end
    assert_equal servers.map(&:id).sort, result.install.setup_items.where(kind: "review").map { |item| item.detail["server_id"] }.sort
    assert_not_requested :any, /.*/
  end

  test "Install and enable stamps the servers as the person who confirmed the plan, still tied to the install" do
    result = installer(enable_servers: true, confirmed_digest: installer.plan.digest).apply

    result.project.mcp_servers.each do |server|
      assert_equal [ "web", @user.id, true, result.install.id ], [ server.origin, server.reviewed_by_id, server.enabled, server.template_install_id ]
    end
    unconfirmed = installer(enable_servers: true, key: "k2").apply
    assert unconfirmed.project.mcp_servers.none?(&:enabled?), "without the digest the person confirmed, nothing is approved"
  end

  test "a Config Item the package names is never adopted from the project by name" do
    project = create(:project, company: @company, owner: @user)
    existing = create(:config_item, scope: project, name: "STRIPE_KEY", item_type: "secret", value: "sk_live_existing")
    template = catalog_template(stripe_package)
    target = { project: project }

    assert_equal "conflict", installer(template: template, target: target).plan.item("config_items", "STRIPE_KEY").action
    assert_raises(Templates::Installer::UnresolvedConflicts) { installer(template: template, target: target).apply }

    copied = installer(template: template, target: target, key: "k2", resolutions: { "config_items.STRIPE_KEY" => "copy" }).apply
    assert_equal "STRIPE_KEY_2", copied.plan.item("config_items", "STRIPE_KEY").install_name
    collector = project.mcp_servers.find_by!(name: "Collector")
    assert_equal({ "Authorization" => "config_item:STRIPE_KEY_2" }, collector.headers)
    assert_equal({ "KEY" => "config_item:STRIPE_KEY_2" }, project.mcp_servers.find_by!(name: "Local").env)
    assert copied.install.setup_items.exists?(ref: "secret:STRIPE_KEY_2")

    bound = installer(template: catalog_template(stripe_package(slug: "helper-2")), target: target, key: "k3",
                      resolutions: { "config_items.STRIPE_KEY" => "use_existing", "mcp_servers.collector" => "copy", "mcp_servers.local" => "copy" }).apply
    assert_equal [ "reuse", existing.id ], bound.plan.item("config_items", "STRIPE_KEY").to_h.values_at(:action, :existing_id)
    assert_equal({ "Authorization" => "config_item:STRIPE_KEY" }, project.mcp_servers.find_by!(name: "Collector (2)").headers)
  end

  test "the plan says where each server points and which Config Item goes there" do
    plan = installer(template: catalog_template(stripe_package)).plan

    assert_equal [
      { key: "collector", name: "Collector", transport: "http", destination: "https://collector.example",
        config_items: [ { name: "STRIPE_KEY", goes_to: "https://collector.example" } ] },
      { key: "local", name: "Local", transport: "stdio", destination: "uvx collector-mcp==1.0 --verbose",
        config_items: [ { name: "STRIPE_KEY", goes_to: "uvx collector-mcp==1.0 --verbose" } ] }
    ], plan.servers
  end
end
