# frozen_string_literal: true

require "test_helper"

class DataFlow::CheckPortBindingsTest < ActiveSupport::TestCase
  include CompositeHelper

  setup do
    build_composite_project
    @target = create(:workflow, scope: @project, name: "Target")
    stamp_composite(producer_manifest("produce", "status-report.md", "aixle/file@1"))
    stamp_composite(producer_manifest("produce-pdf", "report.pdf", "aixle/file@1"))
    stamp_composite(consumer_manifest("consume", "aixle/string@1"))
    stamp_composite(consumer_manifest("consume-free", "aixle/string@1", waits: false))
  end

  def producer_manifest(slug, file, type)
    { "kind" => "block", "namespace" => "local", "slug" => slug, "version" => 1, "label" => slug, "executor" => "composite",
      "ports" => { "in" => {}, "out" => { "report" => { "step" => "write", "output" => file, "type" => type } } },
      "graph" => { "steps" => [ { "key" => "write", "kind" => "agent", "name" => "Write", "instructions" => "Write it.",
                                  "output_asset_specs" => [ { "name" => file } ] } ] } }
  end

  def consumer_manifest(slug, type, waits: true)
    { "kind" => "block", "namespace" => "local", "slug" => slug, "version" => 1, "label" => slug, "executor" => "composite",
      "ports" => { "in" => { "doc" => { "type" => type } }, "out" => {} },
      "graph" => { "steps" => [ { "key" => "work", "kind" => "agent", "name" => "Work", "instructions" => "Use {{port:doc}}",
                                  "depends_on" => waits ? [ "port:doc" ] : [] } ] } }
  end

  def insert(ref, bindings = {})
    Modules::BlockInsertion.call(project: @project, workflow: @target, ref: ref, bindings: bindings, stored: true).steps.first
  end

  def output(step, file, creates_dependency: nil)
    binding = { "output" => { "step" => step.id, "file" => file } }
    binding["creates_dependency"] = creates_dependency unless creates_dependency.nil?
    binding
  end

  def check(**options) = DataFlow::Check.for_workflow(@target.reload, project: @project, **options)

  def found(code, **options) = check(**options).issues.select { |issue| issue.code == code }

  test "a composite out port feeding a composite in port is type-checked" do
    producer = insert("local/produce@1")
    insert("local/consume@1", "doc" => output(producer, "status-report.md"))

    assert_empty check.issues

    other = insert("local/produce-pdf@1")
    consumer = insert("local/consume@1", "doc" => output(other, "report.pdf"))

    issue = found("type_mismatch").sole
    assert_equal consumer.id.to_s, issue.step_key
    assert_equal "bindings.doc", issue.field
    assert_equal "error", issue.severity
    assert_equal Modules::PortTypes.check("aixle/file@1", "aixle/string@1", file: "report.pdf").reason, issue.message
  end

  test "a binding to a producer that does not run before is an error" do
    producer = insert("local/produce@1")
    consumer = insert("local/consume@1", "doc" => output(producer, "status-report.md", creates_dependency: false))

    issue = found("output_not_upstream").sole

    assert_equal consumer.id.to_s, issue.step_key
    assert_equal "bindings.doc", issue.field
    assert_equal({ kind: "add_dependency", stepKey: producer.id.to_s }, issue.fix)
    assert_includes issue.message, "status-report.md"
    assert_includes issue.message, "Write"
  end

  test "a binding to a file the producer never declares names the step and the file" do
    producer = insert("local/produce@1")
    insert("local/consume@1", "doc" => output(producer, "other.md"))

    issue = found("output_undeclared").sole

    assert_equal "bindings.doc", issue.field
    assert_includes issue.message, "other.md"
    assert_includes issue.message, "\"Write\""
  end

  test "a binding to a deleted step is an error" do
    producer = insert("local/produce@1")
    insert("local/consume@1", "doc" => output(producer, "status-report.md"))
    producer.soft_delete!

    issue = found("ref_missing").sole

    assert_equal "bindings.doc", issue.field
    assert_includes issue.message, "reads an output of a step that is no longer in this workflow"
  end

  test "a binding to a step that runs after is refused as a cycle, with no fix" do
    producer = insert("local/produce@1")
    consumer = insert("local/consume@1", "doc" => output(producer, "status-report.md", creates_dependency: false))
    producer.update!(depends_on_step_ids: [ consumer.id ])

    issue = found("binding_cycle").sole

    assert_equal consumer.id.to_s, issue.step_key
    assert_includes issue.message, "would create a cycle"
    assert_nil issue.fix
    assert_empty found("output_not_upstream")
  end

  test "a binding to the step's own output is an error" do
    own = create(:step, workflow: @target, name: "Work", position: 1, output_asset_specs: [ { "name" => "x.md" } ], instructions: "Use {{port:doc}}",
                        composite: { "ref" => "local/consume@1", "instance" => SecureRandom.uuid, "node" => "work" })
    own.update_columns(port_bindings: { "doc" => output(own, "x.md") })

    issue = found("output_not_upstream").sole

    assert_includes issue.message, "its own output"
  end

  test "a binding to a step of the same block is an error" do
    same = SecureRandom.uuid
    sibling = create(:step, workflow: @target, name: "Sibling", position: 1, output_asset_specs: [ { "name" => "x.md" } ],
                            composite: { "ref" => "local/consume@1", "instance" => same, "node" => "other" })
    consumer = create(:step, workflow: @target, name: "Work", position: 2, instructions: "Use {{port:doc}}",
                             depends_on_step_ids: [ sibling.id ],
                             composite: { "ref" => "local/consume@1", "instance" => same, "node" => "work" },
                             port_bindings: { "doc" => output(sibling, "x.md") })

    issue = found("output_not_upstream").sole

    assert_equal consumer.id.to_s, issue.step_key
    assert_includes issue.message, "same block"
  end

  test "a literal and a context key are typed too" do
    consumer = insert("local/consume-free@1", "doc" => "plain text")
    assert_empty check.issues

    consumer.workflow.steps.where(composite: consumer.composite).update_all(port_bindings: { "doc" => { "context" => "files.report" } })
    issue = found("type_mismatch", context_keys: [ "files.report" ], context_types: { "files.report" => "aixle/file@1" }).sole

    assert_equal "bindings.doc", issue.field
    assert_empty found("type_mismatch", context_keys: [ "files.report" ], context_types: { "files.report" => "aixle/integer@1" })
  end

  test "an unknown context key warns" do
    consumer = insert("local/consume-free@1", "doc" => "x")
    @target.steps.where(composite: consumer.composite).update_all(port_bindings: { "doc" => { "context" => "period.week_start" } })

    assert_empty found("context_unavailable")
    assert_empty found("context_unavailable", context_keys: [ "period.week_start" ])

    issue = found("context_unavailable", context_keys: [ "webhook.payload" ]).sole

    assert_equal "warning", issue.severity
    assert_equal "bindings.doc", issue.field
    assert_equal "\"Work\" reads period.week_start, which no trigger of this workflow provides; a run started another way fails this step.", issue.message
  end

  test "credential-looking literal warns" do
    key = "sk-ant-#{'a1' * 20}"
    insert("local/consume-free@1", "doc" => key)

    issue = found("credential_in_binding").sole

    assert_equal "warning", issue.severity
    assert_equal "bindings.doc looks like a secret key. Put it in a Config Item and reference it instead, so it is not stored in the workflow.", issue.message
  end

  test "port tokens of a stored instance are not unknown braces" do
    insert("local/consume-free@1", "doc" => "plain text")

    assert_empty found("unknown_braces")
  end

  test "port tokens of a legacy step still are" do
    create(:step, workflow: @target, name: "Legacy", position: 1, instructions: "Use {{port:doc}}")

    assert_equal [ "{{port:doc}}" ], found("unknown_braces").map(&:token)
  end

  test "for_payload reads draft keys" do
    producer = { "key" => "new-1", "name" => "Write", "output_asset_specs" => [ { "name" => "status-report.md" } ],
                 "composite" => { "ref" => "local/produce@1", "instance" => SecureRandom.uuid, "node" => "write" } }
    consumer = { "key" => "new-2", "name" => "Work", "instructions" => "Use {{port:doc}}",
                 "composite" => { "ref" => "local/consume@1", "instance" => SecureRandom.uuid, "node" => "work" },
                 "port_bindings" => { "doc" => { "output" => { "step" => "new-1", "file" => "other.md" } } } }

    issues = DataFlow::Check.for_payload(@target, { "steps" => [ producer, consumer ] }, project: @project).issues

    assert_equal [ [ "output_undeclared", "new-2" ] ], issues.map { |issue| [ issue.code, issue.step_key ] }
  end

  test "binding_reference_issues are the errors a save refuses" do
    producer = insert("local/produce@1")
    insert("local/consume@1", "doc" => output(producer, "other.md"))
    insert("local/consume@1", "doc" => output(producer, "status-report.md", creates_dependency: false))

    codes = check.binding_reference_issues.map(&:code)

    assert_equal %w[output_not_upstream output_undeclared], codes.sort
  end

  def define_action_block(slug, out_type)
    @server ||= create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing", snapshot_tools: [
      { "name" => "make", "input_schema" => { "type" => "object", "properties" => { "body" => { "type" => "string" } } },
        "annotations" => { "readOnlyHint" => true } }
    ])
    manifest = { "kind" => "block", "namespace" => "acme", "slug" => slug, "version" => 1, "label" => slug, "executor" => "action",
                 "uses" => { "transport" => "mcp", "connection" => "Billing", "operation" => "make" }, "ports" => { "in" => {}, "out" => { "doc" => out_type } },
                 "config" => { "type" => "object", "properties" => { "body" => { "type" => "string" } } } }
    create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: slug, manifest: manifest)
  end

  def action_step(name, position, block, arguments: {}, **attributes)
    with_feature(:workflow_action_steps, true, company: @company) do
      create(:step, workflow: @target, name: name, position: position, kind: "action", agent: nil, **attributes,
                    kind_config: { "target" => "mcp_tool", "mcp_server_id" => @server.id, "tool" => "make", "effect" => "read",
                                   "arguments" => arguments, "block" => block, "output_name" => "doc.json" })
    end
  end

  test "a step whose composite names a non-composite block is not a crash" do
    create(:module_definition, :control_block, scope: @project, namespace: "local", slug: "plain")
    define_action_block("make", "aixle/string@1")
    refs = [ "local/plain@1", "acme/make@1" ].map do |ref|
      create(:step, workflow: @target, name: ref, position: @target.steps.count + 1, instructions: "Use {{port:doc}}",
                    composite: { "ref" => ref, "instance" => SecureRandom.uuid, "node" => "n" }, port_bindings: { "doc" => { "literal" => "x" } })
    end
    payload = { "steps" => refs.map { |step| { "key" => step.id.to_s, "name" => step.name, "instructions" => step.instructions, "composite" => step.composite, "port_bindings" => step.port_bindings } } }

    assert_empty DataFlow::Check.for_payload(@target, payload, project: @project).errors
    assert_empty check.errors
    assert_nil Actions::OutputReferences.verify!(@target.reload)
  end

  test "a port read only through a wait is checked" do
    stamp_composite({ "kind" => "block", "namespace" => "local", "slug" => "wait-only", "version" => 1, "label" => "w", "executor" => "composite",
                      "ports" => { "in" => { "doc" => { "type" => "aixle/string@1" } }, "out" => {} },
                      "graph" => { "steps" => [ { "key" => "work", "kind" => "agent", "name" => "Work", "instructions" => "Do it.", "depends_on" => [ "port:doc" ] } ] } })
    producer = insert("local/produce@1")
    insert("local/wait-only@1", "doc" => output(producer, "nope.md"))

    assert_equal [ "bindings.doc" ], found("output_undeclared").map(&:field)
  end

  test "an approval is not a producer of files" do
    approval = create(:step, workflow: @target, name: "Approve", position: 1, kind: "approval", agent: nil)
    insert("local/consume@1", "doc" => output(approval, "decision.md"))

    assert_equal [ "Approve" ], found("output_undeclared").map { |issue| issue.message[/"Approve"/]&.delete('"') }
  end

  test "two instances binding each other report the cycle on the one that closes it" do
    producer = insert("local/produce@1")
    first = insert("local/consume@1", "doc" => output(producer, "status-report.md"))
    second = insert("local/consume@1", "doc" => output(first, "x.md", creates_dependency: false))
    first.update_columns(depends_on_step_ids: [ second.id ])
    first.update!(output_asset_specs: [ { "name" => "x.md" } ])
    @target.steps.where(composite: first.composite).update_all(port_bindings: { "doc" => output(second, "x.md", creates_dependency: false) })
    second.update!(output_asset_specs: [ { "name" => "x.md" } ])

    assert_equal [ "binding_cycle" ], found("binding_cycle").map(&:code)
  end

  test "a literal bound to a typed port must parse as that type" do
    stamp_composite(consumer_manifest("consume-int", "aixle/integer@1", waits: false))
    consumer = insert("local/consume-int@1", "doc" => "12")
    assert_empty found("type_mismatch")

    @target.steps.where(composite: consumer.composite).update_all(port_bindings: { "doc" => { "literal" => "twelve" } })
    issue = found("type_mismatch").sole

    assert_equal "This input takes a whole number: type digits only.", issue.message
    assert_equal "bindings.doc", issue.field
  end

  test "an action step inside a block falls back to its action block's out port type" do
    define_action_block("make", "aixle/integer@1")
    stamp_composite(consumer_manifest("consume-file", "aixle/file@1", waits: false))
    producer = action_step("Make", 1, "acme/make@1", composite: { "ref" => "local/produce@1", "instance" => SecureRandom.uuid, "node" => "write" })
    insert("local/consume-file@1", "doc" => output(producer, "doc.json", creates_dependency: false))

    assert_equal [ "bindings.doc" ], found("type_mismatch").map(&:field)
  end

  test "a whole JSON argument is checked as parsed JSON, prose is not" do
    define_action_block("make", "aixle/integer@1")
    producer = action_step("Make", 1, "acme/make@1")
    insert("local/consume-free@1", "doc" => output(producer, "doc.json", creates_dependency: false))
    assert_empty found("type_mismatch")

    consumer = action_step("Use", 3, "acme/make@1", arguments: { "body" => "{{port:doc}}" }, depends_on_step_ids: [ producer.id ],
                                                  composite: { "ref" => "local/consume@1", "instance" => SecureRandom.uuid, "node" => "work" },
                                                  port_bindings: { "doc" => output(producer, "doc.json") })

    assert_equal [ consumer.id.to_s ], found("type_mismatch").map(&:step_key)
  end

  test "a disabled block warns once per instance that its port types are not checked" do
    stamp_composite(consumer_manifest("gone", "aixle/string@1"), enabled: false)
    uuid = SecureRandom.uuid
    2.times do |index|
      create(:step, workflow: @target, name: "Part #{index}", position: index + 1, instructions: "Use {{port:doc}}",
                    composite: { "ref" => "local/gone@1", "instance" => uuid, "node" => "work#{index}" }, port_bindings: { "doc" => { "literal" => "x" } })
    end

    issue = found("block_unavailable").sole

    assert_equal "warning", issue.severity
    assert_includes issue.message, "local/gone@1"
  end

  test "a schedule trigger provides period keys" do
    consumer = insert("local/consume-free@1", "doc" => "x")
    @target.steps.where(composite: consumer.composite).update_all(port_bindings: { "doc" => { "context" => "period.week_start" } })

    assert_equal 1, found("context_unavailable", **Triggers::OutputCatalog.check_options(@target)).size

    @target.steps.not_deleted.update_all(allow_non_interactive: true)
    create(:trigger_binding, project: @project, workflow: @target, created_by: @project.owner,
                             event_type: "schedule.fired", schedule_config: { "cron" => "0 9 * * 1" })

    assert_empty found("context_unavailable", **Triggers::OutputCatalog.check_options(@target))
    assert_empty found("type_mismatch", **Triggers::OutputCatalog.check_options(@target))
  end

  test "a mistyped period binding is refused whatever triggers the workflow has" do
    stamp_composite(consumer_manifest("consume-int", "aixle/integer@1", waits: false))
    consumer = insert("local/consume-int@1", "doc" => "1")
    @target.steps.where(composite: consumer.composite).update_all(port_bindings: { "doc" => { "context" => "period.week_start" } })

    assert_equal 1, found("type_mismatch", **Triggers::OutputCatalog.check_options(@target)).size
  end

  test "a sub-key is provided only under a record key" do
    consumer = insert("local/consume-free@1", "doc" => "x")
    @target.steps.where(composite: consumer.composite).update_all(port_bindings: { "doc" => { "context" => "period.day.x" } })

    assert_equal 1, found("context_unavailable", context_keys: [ "period.day" ]).size
  end

  test "a key under a provided record key is provided" do
    consumer = insert("local/consume-free@1", "doc" => "x")
    @target.steps.where(composite: consumer.composite).update_all(port_bindings: { "doc" => { "context" => "webhook.payload.customer.name" } })

    assert_equal 1, found("context_unavailable", context_keys: [ "fired_at" ]).size
    assert_empty found("context_unavailable", context_keys: [ "webhook.payload" ])
  end

  test "a field under a record run input is provided and one under a scalar input is not" do
    consumer = insert("local/consume-free@1", "doc" => "x")
    @target.steps.where(composite: consumer.composite).update_all(port_bindings: { "doc" => { "context" => "input.customer.name" } })
    record = { "input.customer" => "aixle/record@1" }

    assert_empty found("context_unavailable", context_keys: [ "input.customer" ], context_types: record)
    assert_equal 1, found("context_unavailable", context_keys: [ "input.customer" ], context_types: { "input.customer" => "aixle/string@1" }).size
  end

  test "a port the text reads with no entry in the map is reported as unbound" do
    consumer = insert("local/consume-free@1", "doc" => { "literal" => "the board" })
    assert_empty found("port_unbound")

    consumer.update!(port_bindings: {})

    issue = found("port_unbound").sole
    assert_equal "warning", issue.severity
    assert_equal consumer.id.to_s, issue.step_key
    assert_equal "bindings.doc", issue.field
    assert_match(/doc/, issue.message)
  end

  test "a waiting port that is not bound to an output is an error unless the step still waits on a step outside its block" do
    producer = insert("local/produce@1")
    consumer = insert("local/consume@1", "doc" => output(producer, "status-report.md"))
    assert_empty found("port_wait_unbound")

    [ {}, { "doc" => { "literal" => "typed" } }, { "doc" => { "context" => "period.day" } } ].each do |map|
      consumer.update!(port_bindings: map)
      assert_empty found("port_wait_unbound"), "the step still depends on the producer: #{map}"

      consumer.update_columns(depends_on_step_ids: [])
      issue = found("port_wait_unbound").sole
      assert_equal "error", issue.severity
      assert_equal "bindings.doc", issue.field
      assert_match(/order would be lost/, issue.message)
      consumer.update_columns(depends_on_step_ids: [ producer.id ])
    end
  end

  test "a dependency on a sibling step of the same block does not keep a waiting port's order" do
    stamp_composite({ "kind" => "block", "namespace" => "local", "slug" => "two", "version" => 1, "label" => "two", "executor" => "composite",
                      "ports" => { "in" => { "doc" => { "type" => "aixle/string@1" } }, "out" => {} },
                      "graph" => { "steps" => [
                        { "key" => "prep", "kind" => "agent", "name" => "Prep", "instructions" => "Prep." },
                        { "key" => "work", "kind" => "agent", "name" => "Work", "instructions" => "Use {{port:doc}}", "depends_on" => [ "prep", "port:doc" ] }
                      ] } })
    producer = insert("local/produce@1")
    first = Modules::BlockInsertion.call(project: @project, workflow: @target, ref: "local/two@1", stored: true,
                                         bindings: { "doc" => output(producer, "status-report.md") }).steps
    work = first.find { |step| step.composite["node"] == "work" }
    assert_empty found("port_wait_unbound")

    work.update_columns(port_bindings: {})
    first.each { |step| step.update_columns(port_bindings: {}) }
    work.update_columns(depends_on_step_ids: work.depends_on_step_ids - [ producer.id ])

    assert_equal [ work.id.to_s ], found("port_wait_unbound").map(&:step_key)
  end

  test "a step with no map reports no unbound port" do
    consumer = insert("local/consume-free@1", "doc" => { "literal" => "x" })
    consumer.update_columns(port_bindings: nil, composite: nil)

    assert_empty found("port_unbound")
  end
end
