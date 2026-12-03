# frozen_string_literal: true

require "test_helper"

module Workflows
  class LoopExtractorPlanTest < ActiveSupport::TestCase
    include CompositeHelper

    setup do
      build_composite_project
      build_pipeline
      enable_company_feature(:workflow_control_nodes, @company)
      @list = create(:step, workflow: @workflow, name: "List clients", position: 10, kind: "action",
                            kind_config: rest_config("read", "output_name" => "clients.json"))
      @items = { "step_id" => @list.id, "file" => "clients.json" }
      @next_position = 200
    end

    def solo(name = "Solo", position: (@next_position += 1), **attrs)
      create(:step, workflow: @workflow, name: name, position: position, instructions: "Just do it", **attrs)
    end

    def plan(steps, items: @items, name: "Per client", **options)
      LoopExtractor.new(workflow: @workflow, step_ids: Array(steps).map { |step| step.respond_to?(:id) ? step.id : step },
                        items: items, name: name, user: @user, **options).plan
    end

    def stamp_doc_reader(port)
      stamp_composite({ "kind" => "block", "namespace" => "local", "slug" => "doc-reader", "version" => 1, "label" => "Doc reader",
                        "executor" => "composite", "ports" => { "in" => { "doc" => port }, "out" => {} },
                        "graph" => { "steps" => [ { "key" => "read", "kind" => "agent", "name" => "Read", "instructions" => "Read {{port:doc}}" } ] } })
    end

    def refused(steps, **options)
      assert_raises(LoopExtractor::Invalid) { plan(steps, **options) }.message
    end

    test "the picked list becomes the items binding and the body gets an item input" do
      step = solo
      result = plan(step, item_key: "id")

      assert_equal({ "output" => { "step" => @list.id, "file" => "clients.json" } }, result.node[:kind_config]["for_each"]["items"])
      assert_equal "id", result.node[:kind_config]["for_each"]["item_key"]
      assert_equal 25, result.node[:kind_config]["for_each"]["max_items"]
      assert_equal 3, result.node[:kind_config]["for_each"]["max_parallel"]
      assert_equal "continue", result.node[:kind_config]["for_each"]["on_item_failure"]
      item = result.body_inputs.find { |input| input[:name] == "item" }
      assert_equal Modules::PortTypes::RECORD, item[:type]
      assert_nil item[:bound_to]
      assert_equal [ @list.id ], result.dependencies
      assert_equal [ "solo" ], result.body_steps.pluck(:key)
      assert_equal [ step.id ], result.body_steps.pluck(:source_step_id)
      assert_empty result.collects
      assert_empty result.repoints
    end

    test "a context key can be the list" do
      result = plan(solo, items: { "context" => "input.clients" })

      assert_equal({ "context" => "input.clients" }, result.node[:kind_config]["for_each"]["items"])
      assert_empty result.dependencies
    end

    test "an output of an unselected step read inside becomes a named body input bound to it" do
      result = plan(@summarise)

      input = result.body_inputs.find { |row| row[:name] == "fetch_invoice_invoice" }
      assert_equal Modules::PortTypes::RECORD, input[:type]
      assert_equal({ "output" => { "step" => @fetch.id, "file" => "invoice.json" } }, input[:bound_to])
      assert_equal input[:bound_to], result.node[:kind_config]["inputs"]["fetch_invoice_invoice"]
      assert_equal "Summarise {{context:input.fetch_invoice_invoice}}", result.body_steps.first[:instructions]
      assert_equal [ @fetch.id, @list.id ], result.dependencies
      assert_empty result.body_steps.first[:depends_on]
    end

    test "a dependency with no data stays a dependency of the node" do
      @summarise.update!(instructions: "Summarise it")

      result = plan(@summarise)

      assert_equal [ "item" ], result.body_inputs.pluck(:name)
      assert_equal [ @fetch.id, @list.id ], result.dependencies
      assert_empty result.body_steps.first[:depends_on]
    end

    test "a run input read inside becomes a body input bound to the same value, and the period is left alone" do
      @workflow.update!(config: { "inputs" => [ { "name" => "region", "label" => "Region", "type" => Modules::PortTypes::STRING, "required" => true } ] })
      step = solo(instructions: "Region {{context:input.region}} on {{context:period.day}}")

      result = plan(step)

      input = result.body_inputs.find { |row| row[:name] == "region" }
      assert_equal Modules::PortTypes::STRING, input[:type]
      assert_equal({ "context" => "input.region" }, input[:bound_to])
      assert_equal({ "context" => "input.region" }, result.node[:kind_config]["inputs"]["region"])
      assert_equal %w[item region], result.body_inputs.pluck(:name).sort
      assert_equal "Region {{context:input.region}} on {{context:period.day}}", result.body_steps.first[:instructions]
    end

    test "a run input the workflow does not declare is refused" do
      assert_match(/input\.region/, refused(solo(instructions: "{{context:input.region}}")))
    end

    test "a selected output read outside is collected and the reader is repointed" do
      report = create(:step, workflow: @workflow, name: "Report", position: 30, depends_on_step_ids: [ @summarise.id ],
                             instructions: "Report {{output:#{@summarise.id}:summary.md}}")

      result = plan(@summarise)

      assert_equal [ { step_key: "summarise", output_name: "summary.md" } ], result.collects
      assert_equal [ { "step_key" => "summarise", "output_name" => "summary.md" } ], result.node[:kind_config]["collect"]
      assert_includes result.repoints, { reader_step_id: report.id, from: "output:#{@summarise.id}:summary.md", to: "output:node:run/summary.md.json" }
      assert_includes result.repoints, { reader_step_id: report.id, from: "depends_on:#{@summarise.id}", to: "depends_on:node" }
    end

    test "a reader whose port cannot take a list is refused, naming the reader and the file" do
      stamp_doc_reader({ "type" => Modules::PortTypes::STRING })
      create(:step, workflow: @workflow, name: "Doc reader", position: 30, instructions: "Read {{port:doc}}",
                    composite: { "ref" => "local/doc-reader@1", "instance" => SecureRandom.uuid, "node" => "read" },
                    port_bindings: { "doc" => { "output" => { "step" => @summarise.id, "file" => "summary.md" } } })

      message = refused(@summarise)

      assert_match(/Doc reader/, message)
      assert_match(/summary\.md/, message)
      assert_match(/list/, message)
    end

    test "a selected step that reads the whole list is refused" do
      step = solo(instructions: "Each of {{output:#{@list.id}:clients.json}}")

      assert_match(/reads the whole list/, refused(step))
      assert_match(/reads the whole list/, refused(solo("Other", position: 21, instructions: "{{context:input.clients}}"), items: { "context" => "input.clients" }))
    end

    test "a branch edge crossing the boundary is refused in both directions" do
      condition = create(:step, workflow: @workflow, name: "Check", position: 20, kind: "action",
                                kind_config: { "target" => "condition", "expression" => "a", "arguments" => {} })
      inside = solo("On then", position: 21, depends_on_step_ids: [ condition.id ],
                              branch_dependencies: { condition.id.to_s => "then" })

      assert_match(/Check/, refused(inside))
      assert_match(/On then/, refused(condition))
      result = plan([ condition, inside ])
      assert_equal({ "check" => "then" }, result.body_steps.find { |entry| entry[:key] == "on_then" }[:branch_dependencies])
      assert_equal [ "check" ], result.body_steps.find { |entry| entry[:key] == "on_then" }[:depends_on]
    end

    test "a partly selected composite instance is refused" do
      instance = SecureRandom.uuid
      first = solo("First", position: 20, composite: { "ref" => "local/x@1", "instance" => instance, "node" => "a" }, port_bindings: {})
      second = solo("Second", position: 21, composite: { "ref" => "local/x@1", "instance" => instance, "node" => "b" }, port_bindings: {})

      assert_match(/First/, refused(first))
      assert_nothing_raised { plan([ first, second ]) }
    end

    test "steps of a block without an instance id are not taken for one instance" do
      first = solo("First")
      second = solo("Second")
      [ first, second ].each { |step| step.update_columns(composite: { "ref" => "local/x@1" }) }

      assert_nothing_raised { plan(first) }
    end

    test "a long unsaved id is cut in the refusal" do
      assert_operator refused([ "x" * 100 ]).length, :<, 100
    end

    test "a Start node, a Wrapper action and a loop in the selection are refused" do
      assert_match(/Start/, refused([ "start" ]))

      wrapper = solo("Wrap")
      wrapper.update_columns(kind: "action", kind_config: { "target" => "wrapper" })
      assert_match(/Wrap is a Wrapper action/, refused(wrapper))

      loop_step = solo("Loop", position: 21)
      loop_step.update_columns(kind: "run_workflow", kind_config: { "for_each" => { "items" => { "context" => "input.x" } } })
      assert_match(/Loop already repeats a workflow, and loops don't nest/, refused(loop_step))

      plain = solo("Runner", position: 22)
      plain.update_columns(kind: "run_workflow", kind_config: { "workflow_id" => @workflow.id })
      assert_match(/Runner runs another workflow/, refused(plain))
    end

    test "the step that gives the list stays outside even when it is selected" do
      step = solo

      result = plan([ @list, step ])

      assert_equal [ step.id ], result.body_steps.pluck(:source_step_id)
      assert_equal [ "List clients gives the loop its list, so it stays outside the loop." ], result.warnings
      assert_match(/besides the one that gives the list/, refused([ @list ]))
    end

    test "a reader outside that names a selected step is refused" do
      create(:step, workflow: @workflow, name: "Mentions", position: 30, instructions: "After {{step:#{@summarise.id}}}")

      assert_match(/Mentions mentions Summarise, which would move into the loop/, refused(@summarise))
    end

    test "an items file that is not json and an item key that is not an expression are refused" do
      assert_match(/must read a \.json file/, refused(solo, items: { "step_id" => @summarise.id, "file" => "summary.md" }))
      assert_match(/item_key/, refused(solo, item_key: "[[["))
    end

    test "a send without its approval in the selection is refused" do
      assert_equal "Include the approval step Approve in the loop: Send invoice (send) must run after it.", refused([ @summarise, @send ])
      assert_nothing_raised { plan([ @summarise, @approve, @send ]) }
    end

    test "more than the step cap is refused" do
      steps = Array.new(21) { |i| solo("Extra #{i}", position: 100 + i) }

      assert_equal "A loop body holds at most 20 steps; you picked 21.", refused(steps)
    end

    test "duplicate, unsaved, deleted and foreign step ids are refused and nothing is looked up elsewhere" do
      step = solo
      other = create(:step, workflow: create(:workflow, scope: @project, name: "Other"), position: 1)
      outsider = create(:company)
      foreign_project = create(:project, company: outsider, owner: create(:user, :admin, :onboarding_completed, company: outsider))
      stranger = create(:step, workflow: create(:workflow, scope: foreign_project, name: "Stranger"), position: 1)
      gone = solo("Gone", position: 25)
      gone.update_columns(deleted_at: Time.current)

      assert_equal "Pick each step once.", refused([ step.id, step.id ])
      assert_match(/Save the workflow first/, refused([ "new-1" ]))
      assert_match(/Steps #{other.id} are not in this workflow/, refused([ other.id ]))
      assert_match(/Steps #{stranger.id} are not in this workflow/, refused([ step.id, stranger.id ]))
      assert_match(/Steps #{gone.id} are not in this workflow/, refused([ gone.id ]))
      assert_equal "Pick at least one step.", refused([])
    end

    test "a list from a step of another workflow, a name left blank or taken, and an items source that is not a json file are refused" do
      other = create(:step, workflow: create(:workflow, scope: @project, name: "Other"), position: 1, kind: "action",
                            kind_config: rest_config("read", "output_name" => "clients.json"))

      assert_match(/not in this workflow/, refused(solo, items: { "step_id" => other.id, "file" => "clients.json" }))
      assert_match(/does not declare an output nope\.json/, refused(solo, items: { "step_id" => @list.id, "file" => "nope.json" }))
      assert_match(/\.json/, refused(solo, items: { "step_id" => @summarise.id, "file" => "summary.md" }))
      assert_match(/what to repeat over/i, refused(solo, items: {}))
      assert_equal "Give the loop a name.", refused(solo, name: " ")
      create(:workflow, scope: @project, name: "Invoices / Per client")
      assert_match(/already exists/, refused(solo))
    end

    test "more than twenty collected outputs or body inputs are refused" do
      names = Array.new(21) { |i| "f#{i}.md" }
      producer = create(:step, workflow: @workflow, name: "Many", position: 40, output_asset_specs: names.map { |name| { "name" => name } })
      tokens = names.map { |name| "{{output:#{producer.id}:#{name}}}" }.join(" ")

      assert_match(/at most 20 inputs/, refused(solo(instructions: tokens)))

      inside = create(:step, workflow: @workflow, name: "Inside", position: 41, output_asset_specs: names.map { |name| { "name" => name } })
      create(:step, workflow: @workflow, name: "Reader", position: 42, instructions: names.map { |name| "{{output:#{inside.id}:#{name}}}" }.join(" "))

      assert_match(/collects at most 20/, refused(inside))
    end

    test "a selection with no boundary crossing still plans, and keys are unique and stable" do
      first = solo("Same", position: 20)
      second = solo("Same", position: 21)

      result = plan([ first, second ])

      assert_equal %w[same same_2], result.body_steps.pluck(:key)
      assert_equal result.body_steps.pluck(:key), plan([ second, first ]).body_steps.pluck(:key)
      assert_equal [ "item" ], result.body_inputs.pluck(:name)
    end

    test "a reader whose block argument is typed and cannot take a list is refused" do
      %w[invoice].each do |slug|
        create(:module_definition, scope: @project, kind: "type", namespace: "acme", slug: slug,
                                   manifest: { "kind" => "type", "namespace" => "acme", "slug" => slug, "version" => 1, "label" => slug, "schema" => { "type" => "string" } })
      end
      server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing", snapshot_tools: [
        { "name" => "use", "input_schema" => { "type" => "object", "properties" => { "doc" => { "type" => "string" } } }, "annotations" => { "readOnlyHint" => true } }
      ])
      create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: "use",
                                 manifest: { "kind" => "block", "namespace" => "acme", "slug" => "use", "version" => 1, "label" => "use", "executor" => "action",
                                             "uses" => { "transport" => "mcp", "connection" => "Billing", "operation" => "use" },
                                             "ports" => { "in" => {}, "out" => { "done" => Modules::PortTypes::STRING } },
                                             "config" => { "type" => "object", "properties" => { "doc" => { "type" => "string", "x-type" => "acme/invoice@1" } } } })
      create(:step, workflow: @workflow, name: "Use", position: 30, kind: "action", agent: nil, depends_on_step_ids: [ @summarise.id ],
                    kind_config: { "target" => "mcp_tool", "mcp_server_id" => server.id, "tool" => "use", "effect" => "read",
                                   "arguments" => { "doc" => "{{output:#{@summarise.id}:summary.md}}" }, "block" => "acme/use@1" })

      message = refused(@summarise)

      assert_match(/Use reads summary\.md/, message)
      assert_match(/list/, message)
    end

    test "a Run a workflow or For each reader of a selected output is refused" do
      reader = create(:step, workflow: @workflow, name: "Runner", position: 30)
      binding = { "output" => { "step" => @summarise.id, "file" => "summary.md" } }
      reader.update_columns(kind: "run_workflow", kind_config: { "workflow_id" => @workflow.id, "inputs" => { "doc" => binding } })

      assert_match(/Runner hands Summarise's output to a workflow it runs/, refused(@summarise))

      reader.update_columns(kind_config: { "workflow_id" => @workflow.id, "for_each" => { "items" => binding } })
      assert_match(/Runner hands Summarise's output to a workflow it runs/, refused(@summarise))
    end

    test "a step between two selected steps is refused" do
      first = solo("First")
      between = solo("Between", depends_on_step_ids: [ first.id ])
      last = solo("Last", depends_on_step_ids: [ between.id ])

      assert_match(/Between runs between steps of the loop/, refused([ first, last ]))
      assert_nothing_raised { plan([ first, between, last ]) }
    end

    test "a send outside whose approval moves into the loop is refused" do
      assert_match(/Send invoice \(send\) must run after the approval Approve, which would move into the loop/, refused([ @summarise, @approve ]))
    end

    test "a list that is not a list of records is refused" do
      text = create(:step, workflow: @workflow, name: "Names", position: 32, kind: "action",
                           kind_config: { "target" => "transform", "expression" => "a", "arguments" => {}, "output_format" => "text", "output_name" => "names.txt" })

      assert_match(/Names gives text, not a list of records/, refused(solo, items: { "step_id" => text.id, "file" => "names.txt" }))
    end

    test "a body input read from another loop's list is refused, and a json record carries the 4 KB note" do
      producer = create(:step, workflow: @workflow, name: "Inner", position: 33)
      producer.update_columns(kind: "run_workflow", kind_config: { "workflow_id" => @workflow.id, "output_name" => "run", "for_each" => { "items" => { "context" => "input.x" } } })

      assert_match(/reads run\/items\.json from Inner, which is a list/, refused(solo(instructions: "{{output:#{producer.id}:run/items.json}}")))
      assert_includes plan(@summarise).warnings, "Summarise reads invoice.json from Fetch invoice; the loop hands it over as a record of at most 4 KB."
    end

    test "an output the unselected producer does not declare is refused, inside and outside" do
      assert_match(/Fetch invoice does not declare an output nope\.json/, refused(solo(instructions: "{{output:#{@fetch.id}:nope.json}}")))

      create(:step, workflow: @workflow, name: "Reader", position: 34, instructions: "{{output:#{@summarise.id}:nope.md}}")
      assert_match(/Summarise does not declare an output nope\.md/, refused(@summarise))
    end

    test "port bindings, action arguments and sub-steps are rewritten to the body's keys and inputs" do
      @workflow.update!(config: { "inputs" => [ { "name" => "region", "label" => "Region", "type" => Modules::PortTypes::STRING, "required" => true } ] })
      inside = create(:step, workflow: @workflow, name: "Inside", position: 35, output_asset_specs: [ { "name" => "x.md" } ])
      bound = solo("Bound", composite: { "ref" => "local/x@1", "instance" => SecureRandom.uuid, "node" => "a" },
                            port_bindings: { "a" => { "output" => { "step" => @fetch.id, "file" => "invoice.json" } },
                                             "b" => { "context" => "input.region" },
                                             "c" => { "output" => { "step" => inside.id, "file" => "x.md" } },
                                             "d" => { "literal" => "text" } })
      acting = solo("Acting")
      acting.update!(kind: "action", kind_config: rest_config("read", "output_name" => "r.json", "arguments" => { "body" => "{{output:#{@fetch.id}:invoice.json}}" }))
      noted = solo("Noted")
      create(:sub_step, step: noted, instructions: "See {{output:#{@fetch.id}:invoice.json}} and {{output:#{inside.id}:x.md}}")

      result = plan([ bound, inside, acting, noted ])
      steps = result.body_steps.index_by { |entry| entry[:key] }

      assert_equal({ "a" => { "context" => "input.fetch_invoice_invoice" }, "b" => { "context" => "input.region" },
                     "c" => { "output" => { "step" => "inside", "file" => "x.md" } }, "d" => { "literal" => "text" } }, steps["bound"][:port_bindings])
      assert_includes result.body_inputs.pluck(:name), "region"
      assert_equal({ "body" => "{{context:input.fetch_invoice_invoice}}" }, steps["acting"][:kind_config]["arguments"])
      assert_equal [ "See {{context:input.fetch_invoice_invoice}} and {{output:inside:x.md}}" ], steps["noted"][:sub_steps].pluck(:instructions)
    end

    test "a step mentioned inside by an unselected step says its name, with a warning" do
      step = solo(instructions: "After {{step:#{@fetch.id}}}")

      result = plan(step)

      assert_equal "After Fetch invoice", result.body_steps.first[:instructions]
      assert_includes result.warnings, "Solo mentioned Fetch invoice, which is not in the loop; it now says its name."
    end

    test "the planned node config passes the validators save would run" do
      result = plan(@summarise)

      assert_empty Workflows::ForEach.errors(result.node[:kind_config]["for_each"])
      assert_empty Workflows::RunInputs.declaration_errors(result.body_inputs.map { |input| input.slice(:name, :label, :type, :required).stringify_keys })
    end

    test "planning writes nothing, even with collects, repoints and a block lookup" do
      stamp_doc_reader({})
      create(:step, workflow: @workflow, name: "Report", position: 30, depends_on_step_ids: [ @summarise.id ],
                    instructions: "Report {{output:#{@summarise.id}:summary.md}}")
      reader = create(:step, workflow: @workflow, name: "Doc reader", position: 31, instructions: "Read {{port:doc}}",
                    composite: { "ref" => "local/doc-reader@1", "instance" => SecureRandom.uuid, "node" => "read" },
                    port_bindings: { "doc" => { "output" => { "step" => @summarise.id, "file" => "summary.md" } } })
      counts = -> { [ Step, Workflow, ModuleDefinition, SubStep ].sum { |model| model.unscoped.count } }

      assert_no_difference counts do
        result = plan(@summarise)
        assert_includes result.repoints.pluck(:reader_step_id), reader.id
      end
    end
  end
end
