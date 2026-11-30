# frozen_string_literal: true

require "test_helper"

class Templates::ExporterV2Test < ActiveSupport::TestCase
  ALLOWED_ID_KEYS = %w[].freeze
  BLOCK = "aixle/kpi-narrative@1"

  include CanvasTemplateHelper

  setup do
    @scenario = WorkflowCanvasScenario.new.build
    @project = @scenario.project
    canvas = build_canvas_workflow(@scenario)
    @workflow, @ga4, @kpis, @review, @connector, @operation = canvas.workflow, canvas.ga4, canvas.kpis, canvas.review, canvas.connector, canvas.operation
  end

  def input(name, **extra) = canvas_run_input(name, **extra)

  def export(**options)
    Templates::Exporter.new(project: @project, namespace: "acme", slug: "exported", name: "Exported", include_board: false, **options).call
  end

  def refusal(**options) = assert_raises(Templates::Exporter::ExportError) { export(**options) }

  def steps_of(result) = result.package.definition.dig("workflows", 0, "steps")

  test "a canvas exports as v2 with its wiring by step key" do
    definition = export.package.definition
    assert_equal 2, definition["format_version"]
    workflow = definition["workflows"].sole
    assert_equal [ "client", "ga4_property" ], workflow["run_inputs"].pluck("name")
    write = workflow["steps"].find { |s| s["key"] == "write_the_kpi_narrative" }
    assert_equal({ "ref" => BLOCK, "instance" => "i1", "node" => "write" }, write["composite"])
    assert_equal({ "output" => { "step" => "kpis", "file" => "kpis.txt" }, "creates_dependency" => true }, write.dig("port_bindings", "metrics"))
    assert_equal({ "context" => "input.client" }, write.dig("port_bindings", "context"))
    assert_includes write["instructions"], "{{port:metrics}}"
    review = workflow["steps"].find { |s| s["key"] == "review" }
    assert_equal({ "label" => "Review", "required" => true }, review.dig("kind_config", "reviewer_placeholder"))
    assert review["kind_config"].key?("notify")
    refute review.dig("kind_config", "notify")
    assert_not review["kind_config"].key?("reviewers")
  end

  test "every step of a v2 package is written in v2 mode, the Transform and the Read a URL included" do
    steps = steps_of(export)

    transform = steps.find { |s| s["key"] == "kpis" }
    assert_equal({ "target" => "transform", "effect" => "read", "output_name" => "kpis.txt", "output_format" => "text",
                   "expression" => "report", "arguments" => { "report" => "{{output:ga4:ga4.json}}" } }, transform["kind_config"])
    assert_equal "{{context:input.ga4_property}}", steps.find { |s| s["key"] == "ga4" }.dig("kind_config", "arguments", "property")
  end

  test "a block that is not available to export is written into the step's text with a note" do
    write = @workflow.steps.find_by!(name: "Write the KPI narrative")
    map = write.port_bindings.merge("context" => { "literal" => "Q3" })
    @workflow.steps.where.not(composite: nil).update_all(port_bindings: map, composite: { "ref" => "local/gone@1", "instance" => "x", "node" => "write" })

    result = export
    write = steps_of(result).find { |s| s["key"] == "write_the_kpi_narrative" }

    assert_not write.key?("composite")
    assert_not write.key?("port_bindings")
    assert_includes result.notes, "workflow Weekly digest step Write the KPI narrative came from the block local/gone@1, which is not available to export; its inputs are written into the step's text."
    assert_not_includes write["instructions"], "{{port:"
    assert_includes write["instructions"], "{{output:kpis:kpis.txt}}"
  end

  test "the exporting person names the reviewer role" do
    review = steps_of(export(reviewer_labels: { @review.id => "  Account manager " })).find { |s| s["key"] == "review" }
    assert_equal "Account manager", review.dig("kind_config", "reviewer_placeholder", "label")
  end

  test "a blank reviewer label falls back to the step name" do
    review = steps_of(export(reviewer_labels: { @review.id => "   ", 0 => "unknown ids are ignored" })).find { |s| s["key"] == "review" }
    assert_equal "Review", review.dig("kind_config", "reviewer_placeholder", "label")
  end

  test "the step name used as the reviewer role is cleaned, and a name with nothing left reads Reviewer" do
    @review.update_columns(name: "Re\u202Eview\u0007")
    assert_equal "Review", steps_of(export).find { |s| s["kind"] == "approval" }.dig("kind_config", "reviewer_placeholder", "label")

    @review.update_columns(name: "\u200B\u200B")
    assert_equal "Reviewer", steps_of(export).find { |s| s["kind"] == "approval" }.dig("kind_config", "reviewer_placeholder", "label")
  end

  test "a secret value in a literal, a default or an argument stops the export without echoing it" do
    @project.config_items.create!(name: "GA4_TOKEN", item_type: "secret", value: "s3cr3t-value-123")
    @workflow.update!(config: @workflow.config.merge("inputs" => [ input("client"), input("ga4_property", default: "s3cr3t-value-123") ]))
    @ga4.update_columns(kind_config: @ga4.kind_config.merge("arguments" => { "property" => "id s3cr3t-value-123" }))
    error = refusal
    assert_includes error.errors, "workflows.0.run_inputs.1.default holds the value of the secret GA4_TOKEN; reference the secret instead"
    assert_includes error.errors, "workflows.0.steps.0.kind_config.arguments.property holds the value of the secret GA4_TOKEN; reference the secret instead"
    assert_not_includes error.message, "s3cr3t-value-123"
  end

  test "a secret value inside a list argument stops the export" do
    @project.config_items.create!(name: "GA4_TOKEN", item_type: "secret", value: "s3cr3t-value-123")
    @ga4.update_columns(kind_config: @ga4.kind_config.merge("arguments" => { "ids" => [ "x", "id s3cr3t-value-123" ] }))
    assert_includes refusal.errors, "workflows.0.steps.0.kind_config.arguments.ids.1 holds the value of the secret GA4_TOKEN; reference the secret instead"
  end

  test "an argument that looks project-specific is not noted" do
    @ga4.update_columns(kind_config: @ga4.kind_config.merge("arguments" => { "property" => "987654321" }))
    assert(export.notes.none? { |note| note.include?("kind_config") })
  end

  test "instances are numbered by first appearance" do
    @scenario.insert_block(BLOCK, at: { "x" => 400, "y" => 300 }, bindings: { "metrics" => "plain", "context" => "text" })
    composites = steps_of(export).filter_map { |s| s["composite"] }
    assert_equal [ [ "i1", "write" ], [ "i1", "review" ], [ "i2", "write" ], [ "i2", "review" ] ], composites.map { |c| c.values_at("instance", "node") }
  end

  def seed_secret(value = "s3cr3t-value-123") = @project.config_items.create!(name: "GA4_TOKEN", item_type: "secret", value: value)

  def refused_without_echo(value, expected)
    error = refusal
    assert_includes error.errors, "#{expected} holds the value of the secret GA4_TOKEN; reference the secret instead"
    assert_not_includes error.message, value
  end

  test "a secret value written into agent text from an unexportable block's literal port stops the export" do
    seed_secret
    map = { "metrics" => { "literal" => "plain" }, "context" => { "literal" => "s3cr3t-value-123" } }
    @workflow.steps.where.not(composite: nil).update_all(port_bindings: map, composite: { "ref" => "local/gone@1", "instance" => "x", "node" => "write" })
    refused_without_echo("s3cr3t-value-123", "workflows.0.steps.2.instructions")
  end

  test "a secret value in a sub step's text stops the export" do
    seed_secret
    @ga4.sub_steps.create!(name: "Check", instructions: "use s3cr3t-value-123", position: 1)
    refused_without_echo("s3cr3t-value-123", "workflows.0.steps.0.sub_steps.0.instructions")
  end

  test "a secret value in a Transform expression stops the export" do
    seed_secret
    @kpis.update_columns(kind_config: @kpis.kind_config.merge("expression" => "report || 's3cr3t-value-123'"))
    refused_without_echo("s3cr3t-value-123", "workflows.0.steps.1.kind_config.expression")
  end

  test "a secret value in an agent's text, a skill file or a block manifest stops the export" do
    seed_secret
    agent = create(:agent, scope: @project, persona: "call with s3cr3t-value-123")
    skill = create(:skill, scope: @project, name: "report-skill", content: "---\nname: report-skill\ndescription: Reports\n---\ntoken s3cr3t-value-123", origin: :manual, package: nil, source: nil)
    type = create(:module_definition, scope: @project, kind: "type", namespace: "local", slug: "client", version: 1,
                                      manifest: { "kind" => "type", "namespace" => "local", "slug" => "client", "version" => 1,
                                                  "label" => "key s3cr3t-value-123", "schema" => { "type" => "object" } })
    error = refusal(agent_ids: [ agent.id ], skill_ids: [ skill.id ], module_definition_ids: [ type.id ])

    assert_includes error.errors, "agents.0.persona holds the value of the secret GA4_TOKEN; reference the secret instead"
    assert_includes error.errors, "files.skills/report_skill/SKILL.md holds the value of the secret GA4_TOKEN; reference the secret instead"
    assert_includes error.errors, "files.modules/type/client@1.json holds the value of the secret GA4_TOKEN; reference the secret instead"
    assert_not_includes error.message, "s3cr3t-value-123"
  end

  test "a secret value used as an argument name stops the export and is not named in the path" do
    seed_secret
    @ga4.update_columns(kind_config: @ga4.kind_config.merge("arguments" => { "s3cr3t-value-123" => "x" }))
    refused_without_echo("s3cr3t-value-123", "workflows.0.steps.0.kind_config.arguments.(key)")
  end

  test "the credential of a Bearer secret, its JSON-escaped form and a stripped short value are matched like the redactor does" do
    seed_secret("Bearer abcdefgh12345")
    @ga4.update_columns(kind_config: @ga4.kind_config.merge("arguments" => { "property" => "tok abcdefgh12345" }))
    refused_without_echo("abcdefgh12345", "workflows.0.steps.0.kind_config.arguments.property")
  end

  test "a secret with a quote is matched in its JSON-escaped form" do
    seed_secret('quo"te-secret-value')
    @ga4.update_columns(kind_config: @ga4.kind_config.merge("arguments" => { "property" => 'quo\\"te-secret-value' }))
    refused_without_echo("te-secret-value", "workflows.0.steps.0.kind_config.arguments.property")
  end

  test "a padded secret is matched without its padding" do
    seed_secret("  padded-secret-value  ")
    @ga4.update_columns(kind_config: @ga4.kind_config.merge("arguments" => { "property" => "padded-secret-value" }))
    refused_without_echo("padded-secret-value", "workflows.0.steps.0.kind_config.arguments.property")
  end

  test "a secret that is short once stripped is not scanned for" do
    seed_secret("  abcdefg  ")
    @ga4.update_columns(kind_config: @ga4.kind_config.merge("arguments" => { "property" => "abcdefg" }))
    assert_nothing_raised { export }
  end

  test "a secret value in a port literal stops the export" do
    @project.config_items.create!(name: "GA4_TOKEN", item_type: "secret", value: "s3cr3t-value-123")
    write = @workflow.steps.find_by!(name: "Write the KPI narrative")
    map = write.port_bindings.merge("context" => { "literal" => "s3cr3t-value-123" })
    @workflow.steps.where.not(composite: nil).update_all(port_bindings: map)
    assert_includes refusal.errors, "workflows.0.steps.2.port_bindings.context.literal holds the value of the secret GA4_TOKEN; reference the secret instead"
  end

  test "a short secret value is not scanned for" do
    @project.config_items.create!(name: "SHORT", item_type: "secret", value: "abc")
    @workflow.update!(config: @workflow.config.merge("inputs" => [ input("client", default: "abc") ]))
    assert_nothing_raised { export }
  end

  test "the exported package carries no id" do
    definition = export.package.definition
    keys = []
    leaves = []
    walk = lambda do |node, key|
      case node
      when Hash then node.each { |k, v| keys << k; walk.(v, k) }
      when Array then node.each { |v| walk.(v, key) }
      else leaves << [ key, node ]
      end
    end
    walk.(definition, nil)
    assert_empty keys.grep(/_ids?\z/) - ALLOWED_ID_KEYS
    refute_match(/"(user|team)"/, definition.to_json)

    source_ids = @workflow.steps.pluck(:id) + [ @operation.id, @connector.id, @workflow.id, @project.id, @scenario.reviewer.id ]
    assert_empty(leaves.select { |key, value| %w[step id instance].include?(key) && value.is_a?(Integer) })
    assert_empty(leaves.select { |_, value| value.is_a?(String) && source_ids.any? { |id| value.match?(/\A#{id}\z|\{\{(output|step):#{id}\b/) } })
  end

  test "a Read a URL step with a secret is refused" do
    secret = create(:config_item, :secret, scope: @project, name: "READ_TOKEN")
    @project.update!(settings: @project.settings.to_h.merge("http_allowed_hosts" => [ "example.com" ]))
    @scenario.add_step(name: "Fetch", at: { "x" => 0, "y" => 300 }, kind: "action", position: 9,
                       kind_config: { "target" => "http_request", "effect" => "read", "output_name" => "page.json", "secret_id" => secret.id,
                                      "arguments" => { "url" => "https://example.com/x" } })
    assert_includes refusal.errors, "workflow Weekly digest step Fetch: Read a URL steps that send a secret can't be put in a package yet; remove the secret or keep the step out of the export"
  end

  test "a step bound to a step outside the workflow is refused" do
    other = create(:step, workflow: create(:workflow, scope: @project), name: "Elsewhere", position: 1)
    @workflow.steps.where.not(composite: nil).update_all(port_bindings: { "metrics" => { "output" => { "step" => other.id, "file" => "x.txt" } } })
    assert_includes refusal.errors, "workflow Weekly digest step Write the KPI narrative binds an input to a step outside this workflow"
  end

  test "a project-specific literal is noted, not refused" do
    assert_includes export.notes, "workflows.0.run_inputs.1.default looks project-specific (GA4 property); consider an install question ({{inputs.*}})"
  end

  test "a Slack id and a Search Console site are noted as project-specific" do
    @workflow.update!(config: @workflow.config.merge("inputs" => [ input("client", default: "C01234ABCDE"), input("site", default: "sc-domain:example.com") ]))
    notes = export.notes
    assert_includes notes, "workflows.0.run_inputs.0.default looks project-specific (Slack id); consider an install question ({{inputs.*}})"
    assert_includes notes, "workflows.0.run_inputs.1.default looks project-specific (Search Console site); consider an install question ({{inputs.*}})"
  end

  test "a workflow with no v2 feature exports as v1" do
    plain = create(:workflow, scope: @project, name: "Plain")
    create(:step, workflow: plain, name: "Only", position: 1)
    result = export(workflow_ids: [ plain.id ])
    assert_equal 1, result.package.definition["format_version"]
  end

  test "one workflow that needs v2 makes every workflow v2" do
    plain = create(:workflow, scope: @project, name: "Plain")
    create(:step, workflow: plain, name: "Only", position: 1)
    result = export
    assert_equal 2, result.package.definition["format_version"]
    assert_equal 2, result.package.definition["workflows"].size
  end

  test "needs_v2? is true for each feature on its own" do
    exporter = Templates::Exporter.new(project: @project, namespace: "acme", slug: "x", name: "X")
    plain = create(:workflow, scope: @project, name: "Plain")
    step = create(:step, workflow: plain, name: "Only", position: 1)
    assert_not exporter.needs_v2?(plain, [ step ])

    assert exporter.needs_v2?(@workflow, [ step ])
    plain.update!(config: { "inputs" => [ input("a") ] })
    assert exporter.needs_v2?(plain.reload, [ step ])
    plain.update!(config: {})
    step.update_columns(instructions: "Use {{context:input.a}}")
    assert exporter.needs_v2?(plain, [ step.reload ])
    step.update_columns(instructions: "plain", kind: "approval", kind_config: { "notify" => false })
    assert exporter.needs_v2?(plain, [ step.reload ])
    step.update_columns(kind_config: { "reviewers" => [ { "type" => "user", "id" => @scenario.reviewer.id } ] })
    assert exporter.needs_v2?(plain, [ step.reload ])
    step.update_columns(kind: "action", kind_config: { "target" => "transform", "effect" => "read", "output_name" => "a.txt", "expression" => "x" })
    assert exporter.needs_v2?(plain, [ step.reload ])
    step.update_columns(kind_config: { "target" => "http_request", "effect" => "read", "output_name" => "a.txt", "arguments" => { "url" => "https://x.io" } })
    assert exporter.needs_v2?(plain, [ step.reload ])
    step.update_columns(kind_config: {}, port_bindings: {})
    assert exporter.needs_v2?(plain, [ step.reload ])
  end

  test "a composite whose block cannot be exported does not make a v2 package" do
    exporter = Templates::Exporter.new(project: @project, namespace: "acme", slug: "x", name: "X")
    plain = create(:workflow, scope: @project, name: "Plain")
    step = create(:step, workflow: plain, name: "Only", position: 1)
    step.update_columns(composite: { "ref" => "local/missing@1", "instance" => "x", "node" => "n" })
    assert_not exporter.needs_v2?(plain, [ step.reload ])
  end

  test "a canvas that uses a block an installed package brought exports, and the package requires the installer's package" do
    manifest = Modules::BuiltinBlocks.find(BLOCK).to_h.merge("namespace" => "partner", "slug" => "kpi-narrative")
    definition = create(:module_definition, scope: @project, kind: "block", namespace: "partner", slug: "kpi-narrative", version: 1, manifest: manifest)
    install = TemplateInstall.create!(project: @project, namespace: "partner", slug: "blocks", version: 1, commit_sha: "a" * 40,
                                      package_digest: "b" * 64, idempotency_key: SecureRandom.hex(4))
    definition.update_columns(template_install_id: install.id)
    @workflow.steps.not_deleted.where("composite ->> 'ref' = ?", BLOCK).find_each do |step|
      step.update_columns(composite: step.composite.merge("ref" => "partner/kpi-narrative@1"))
    end

    result = export

    assert_equal [ "partner/blocks@1" ], result.package.dependencies.pluck(:ref)
    assert_equal "partner/kpi-narrative@1", steps_of(result).find { |s| s["key"] == "write_the_kpi_narrative" }.dig("composite", "ref")
  end
end
