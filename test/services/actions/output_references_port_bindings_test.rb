# frozen_string_literal: true

require "test_helper"

module Actions
  class OutputReferencesPortBindingsTest < ActiveSupport::TestCase
    include CompositeHelper

    PRODUCER_REF = "local/produce@1"
    CONSUMER_REF = "local/consume@1"

    setup do
      build_composite_project
      @target = create(:workflow, scope: @project, name: "Target")
      stamp_composite(block("produce", "ports" => { "in" => {}, "out" => { "report" => { "step" => "write", "output" => "status-report.md", "type" => "aixle/file@1" } } },
                                       "graph" => { "steps" => [ { "key" => "write", "kind" => "agent", "name" => "Write", "output_asset_specs" => [ { "name" => "status-report.md" } ] } ] }))
      stamp_composite(block("consume", "ports" => { "in" => { "doc" => { "type" => "aixle/string@1" } }, "out" => {} },
                                       "graph" => { "steps" => [ { "key" => "work", "kind" => "agent", "name" => "Work", "instructions" => "Use {{port:doc}}", "depends_on" => [ "port:doc" ] } ] }))
      @producer = create(:step, workflow: @target, name: "Write", position: 1, output_asset_specs: [ { "name" => "status-report.md" } ],
                                composite: { "ref" => PRODUCER_REF, "instance" => SecureRandom.uuid, "node" => "write" })
    end

    def block(slug, **fields)
      { "kind" => "block", "namespace" => "local", "slug" => slug, "version" => 1, "label" => slug, "executor" => "composite" }.merge(fields)
    end

    def wired(name, position, depends_on:, **attributes)
      create(:step, workflow: @target, name: name, position: position, instructions: "Use {{port:doc}}", depends_on_step_ids: depends_on,
                    composite: { "ref" => CONSUMER_REF, "instance" => SecureRandom.uuid, "node" => "work" },
                    port_bindings: { "doc" => { "output" => { "step" => @producer.id, "file" => "status-report.md" } } }, **attributes)
    end

    def specs
      @target.steps.not_deleted.order(:position).map do |step|
        step.attributes.slice(*WorkflowStepSync::STEP_COLUMNS).merge("id" => step.id, "key" => step.id.to_s,
                                                                      "depends_on_step_ids" => step.depends_on_step_ids)
      end
    end

    def save(steps = specs)
      with_feature(:workflow_action_steps, true, company: @company) do
        Versions.save!(@target, actor: Versions::Actor.ui(@user)) { |workflow| WorkflowAggregateSave.new(workflow, { "steps" => steps }).validate!.apply! }
      end
    end

    def refusal(&)
      error = assert_raises(ActiveRecord::RecordInvalid, &)
      error.record.errors.full_messages.join(" ")
    end

    test "deleting a bound producer is refused" do
      wired("Work", 2, depends_on: [ @producer.id ])

      message = refusal do
        Versions.save!(@target, actor: Versions::Actor.ui(@user)) { |workflow| workflow.steps.find(@producer.id).soft_delete! }
      end

      assert_includes message, "reads an output of a step that is no longer in this workflow"
    end

    test "a payload that drops a bound producer never reaches the save" do
      consumer = wired("Work", 2, depends_on: [ @producer.id ])

      error = assert_raises(WorkflowAggregateSave::Invalid) { save(specs.reject { |spec| spec["id"] == @producer.id }) }

      assert_includes error.message, "depends on a step that is not in the workflow"
      assert_equal [ @producer.id, consumer.id ], @target.steps.not_deleted.order(:position).ids
    end

    test "a cycle through a binding is refused" do
      consumer = wired("Work", 2, depends_on: [ @producer.id ])
      payload = specs.map { |spec| spec["id"] == @producer.id ? spec.merge("depends_on_step_ids" => [ consumer.id ]) : spec }

      message = refusal { save(payload) }

      assert_includes message, "would create a cycle"
    end

    test "a binding that reads a step running after it is refused" do
      consumer = wired("Work", 2, depends_on: [])
      @producer.update!(depends_on_step_ids: [ consumer.id ])

      message = refusal { save }

      assert_includes message, "would create a cycle"
    end

    test "a binding to a file the producer does not declare is refused" do
      consumer = wired("Work", 2, depends_on: [ @producer.id ])
      consumer.update!(port_bindings: { "doc" => { "output" => { "step" => @producer.id, "file" => "other.md" } } })

      message = refusal { save }

      assert_includes message, "other.md"
      assert_includes message, "does not declare"
    end

    test "a binding to a step that does not run before is refused" do
      wired("Work", 2, depends_on: [])

      message = refusal { save }

      assert_includes message, "which does not run before it"
    end

    test "an incompatible type is refused" do
      pdf = create(:step, workflow: @target, name: "Pdf", position: 3, output_asset_specs: [ { "name" => "report.pdf" } ],
                          composite: { "ref" => PRODUCER_REF, "instance" => SecureRandom.uuid, "node" => "write" })
      wired("Work", 2, depends_on: [ pdf.id ]).update!(port_bindings: { "doc" => { "output" => { "step" => pdf.id, "file" => "report.pdf" } } })
      stamp_composite(block("produce", "version" => 2, "ports" => { "in" => {}, "out" => { "report" => { "step" => "write", "output" => "report.pdf", "type" => "aixle/file@1" } } },
                                                      "graph" => { "steps" => [ { "key" => "write", "kind" => "agent", "name" => "Write", "output_asset_specs" => [ { "name" => "report.pdf" } ] } ] }))
      pdf.update!(composite: pdf.composite.merge("ref" => "local/produce@2"))

      message = refusal { save }

      assert_includes message, "isn't text"
    end

    test "revision rule holds on a wired graph" do
      revise = SecureRandom.uuid
      writer = create(:step, workflow: @target, name: "Drafter", position: 3,
                             composite: { "ref" => "local/revise@1", "instance" => revise, "node" => "draft" },
                             output_asset_specs: [ { "name" => "draft.md" } ])
      approval = create(:step, workflow: @target, name: "Approve draft", position: 4, kind: "approval", agent: nil, depends_on_step_ids: [ writer.id ],
                               kind_config: { "max_revisions" => 1 }, composite: { "ref" => "local/revise@1", "instance" => revise, "node" => "approve" })
      stamp_composite(block("revise", "ports" => { "in" => {}, "out" => { "draft" => { "step" => "draft", "output" => "draft.md", "type" => "aixle/file@1" } } },
                                      "graph" => { "steps" => [ { "key" => "draft", "kind" => "agent", "name" => "Drafter", "output_asset_specs" => [ { "name" => "draft.md" } ] },
                                                                { "key" => "approve", "kind" => "approval", "name" => "Approve draft", "depends_on" => [ "draft" ],
                                                                  "kind_config" => { "max_revisions" => 1 } } ] }))
      consumer = wired("Work", 2, depends_on: [ writer.id ])
      consumer.update!(port_bindings: { "doc" => { "output" => { "step" => writer.id, "file" => "draft.md" } } })

      message = refusal { save }

      assert_includes message, "the only step that waits on the agent step it re-runs"

      consumer.update!(depends_on_step_ids: [ approval.id ])

      assert_nothing_raised { save }
    end

    test "governance holds on a wired send" do
      send_config = rest_config("send", "output_name" => "sent.json", "arguments" => { "body" => "{{port:doc}}" })
      sender = create(:step, workflow: @target, name: "Send", position: 2, kind: "action", agent: nil, depends_on_step_ids: [ @producer.id ],
                             kind_config: send_config, composite: { "ref" => CONSUMER_REF, "instance" => SecureRandom.uuid, "node" => "work" },
                             port_bindings: { "doc" => { "output" => { "step" => @producer.id, "file" => "status-report.md" } } })

      message = refusal { save }

      assert_includes message, "must run after an approval step"

      approval = create(:step, workflow: @target, name: "Approve", position: 3, kind: "approval", agent: nil, depends_on_step_ids: [ @producer.id ],
                               kind_config: { "on_timeout" => "fail" })
      sender.update!(depends_on_step_ids: [ @producer.id, approval.id ])

      assert_nothing_raised { save }
    end

    test "a port map on a step with no block is refused" do
      create(:step, workflow: @target, name: "Orphan", position: 2).update_columns(port_bindings: { "doc" => { "literal" => "x" } })

      assert_includes refusal { save }, "has no block"
    end

    test "instances whose steps carry different maps report that first" do
      one = wired("Work", 2, depends_on: [ @producer.id ])
      two = create(:step, workflow: @target, name: "Work 2", position: 3, instructions: "Use {{port:doc}}", depends_on_step_ids: [ @producer.id ],
                          composite: one.composite, port_bindings: one.port_bindings)
      two.update_columns(port_bindings: { "doc" => { "output" => { "step" => @producer.id, "file" => "other.md" } } })

      assert_includes refusal { save }, "steps of one block must share the same port bindings"
    end
  end
end
