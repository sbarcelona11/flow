# frozen_string_literal: true

require "test_helper"

module Workflows
  class LoopExtractorTest < ActiveSupport::TestCase
    include CompositeHelper

    setup do
      build_composite_project
      build_pipeline
      enable_company_feature(:workflow_control_nodes, @company)
      create(:agent_credential, user: @user, company: @company)
      @list = create(:step, workflow: @workflow, name: "List clients", position: 10, kind: "action",
                            kind_config: rest_config("read", "output_name" => "clients.json"))
      @items = { "step_id" => @list.id, "file" => "clients.json" }
      @tool = create(:tool, scope: @project)
      @sub = create(:sub_step, step: @summarise, name: "Check totals", position: 1)
      @summarise.update!(tool_ids: [ @tool.id ], canvas_position: { "x" => 400, "y" => 300 })
      @report = create(:step, workflow: @workflow, name: "Report", position: 30, depends_on_step_ids: [ @summarise.id ],
                              instructions: "Report {{output:#{@summarise.id}:summary.md}}")
    end

    def extractor(steps = @summarise, items: @items, name: "Per client", user: @user, workflow: @workflow)
      LoopExtractor.new(workflow: workflow, step_ids: Array(steps).map { |step| step.respond_to?(:id) ? step.id : step },
                        items: items, name: name, user: user)
    end

    def counts
      [ Workflow.count, Step.unscoped.count, SubStep.unscoped.count, EntityVersion.count, StepResourceLink.count ]
    end

    def assert_rolled_back(&)
      before = counts
      parent_steps = @workflow.steps.not_deleted.pluck(:id, :depends_on_step_ids, :instructions)
      assert_raises(LoopExtractor::Invalid, &)
      assert_equal before, counts
      assert_equal parent_steps, @workflow.steps.not_deleted.reload.pluck(:id, :depends_on_step_ids, :instructions)
      assert_nil Workflow.find_by(name: "Invoices / Per client")
    end

    test "the body is a normal workflow holding copies of the selection" do
      result = extractor.call

      body = result[:body].reload
      assert_equal [ "Invoices / Per client", @project.id, nil, nil ], [ body.name, body.scope_id, body.deleted_at, body.draft_of_id ]
      assert_equal %w[item fetch_invoice_invoice], RunInputs.declared(body).map(&:name)
      copy = body.steps.not_deleted.sole
      assert_equal [ "Summarise", 40, [ @tool.id ], { "x" => 0, "y" => 0 } ], [ copy.name, copy.budget_cents, copy.tool_ids, copy.canvas_position ]
      assert_equal "summary.md", copy.output_specs.first.name
      assert_equal [ [ "Check totals", @sub.instructions ] ], copy.sub_steps.map { |sub| [ sub.name, sub.instructions ] }
      assert_equal "Summarise {{context:input.fetch_invoice_invoice}}", copy.instructions
      assert_equal 1, body.current_version_number
    end

    test "inner dependencies and keyed references become the copies' ids" do
      second = create(:step, workflow: @workflow, name: "Tidy", position: 21, depends_on_step_ids: [ @summarise.id ],
                             instructions: "Tidy {{output:#{@summarise.id}:summary.md}} after {{step:#{@summarise.id}}}")

      prep = create(:step, workflow: @workflow, name: "Prep", position: 25, instructions: "Prep")
      @summarise.update!(depends_on_step_ids: [ @fetch.id, prep.id ])

      body = extractor([ second, @summarise, prep ]).call[:body]

      first = body.steps.not_deleted.find_by!(name: "Summarise")
      tidy = body.steps.not_deleted.find_by!(name: "Tidy")
      assert_equal [ body.steps.not_deleted.find_by!(name: "Prep").id ], first.depends_on_step_ids
      assert_equal [ first.id ], tidy.depends_on_step_ids
      assert_equal "Tidy {{output:#{first.id}:summary.md}} after {{step:#{first.id}}}", tidy.instructions
      assert_operator first.position, :<, tidy.position
    end

    test "branch edges and port bindings between selected steps follow the copies, whatever the order selected" do
      condition = create(:step, workflow: @workflow, name: "Check", position: 20, kind: "action",
                                kind_config: { "target" => "condition", "expression" => "a", "arguments" => {} })
      inside = create(:step, workflow: @workflow, name: "On then", position: 21, instructions: "Go", depends_on_step_ids: [ condition.id ],
                             branch_dependencies: { condition.id.to_s => "then" })
      source = create(:step, workflow: @workflow, name: "Source", position: 19, instructions: "Src", output_asset_specs: [ { "name" => "a.md" } ])
      instance = SecureRandom.uuid
      bindings = { "doc" => { "output" => { "step" => source.id, "file" => "a.md" } } }
      first = create(:step, workflow: @workflow, name: "First", position: 22, instructions: "One", depends_on_step_ids: [ source.id ],
                            composite: { "ref" => "local/x@1", "instance" => instance, "node" => "a" }, port_bindings: bindings)
      second = create(:step, workflow: @workflow, name: "Second", position: 23, instructions: "Two", depends_on_step_ids: [ first.id ],
                             composite: { "ref" => "local/x@1", "instance" => instance, "node" => "b" }, port_bindings: bindings)

      body = extractor([ inside, condition, second, first, source ]).call[:body]

      steps = body.steps.not_deleted.index_by(&:name)
      assert_equal({ steps["Check"].id.to_s => "then" }, steps["On then"].branch_dependencies)
      assert_equal [ steps["Check"].id ], steps["On then"].depends_on_step_ids
      assert_equal({ "doc" => { "output" => { "step" => steps["Source"].id, "file" => "a.md" } } }, steps["Second"].port_bindings)
      assert_equal steps["First"].port_bindings, steps["Second"].port_bindings
      assert_equal steps.values_at("Check", "On then").map(&:position), steps.values_at("Check", "On then").map(&:position).sort
    end

    test "the node carries the planned settings and the collect step keys are the copies' ids" do
      result = extractor.call

      node = result[:node].reload
      copy = result[:body].steps.not_deleted.sole
      config = node.kind_config
      assert_equal [ "Per client", "run_workflow", result[:body].id ], [ node.name, node.kind, config["workflow_id"] ]
      assert_equal [ { "step_key" => copy.id.to_s, "output_name" => "summary.md" } ], config["collect"]
      assert_equal({ "items" => { "output" => { "step" => @list.id, "file" => "clients.json" } },
                     "max_items" => 25, "max_parallel" => 3, "on_item_failure" => "continue" }, config["for_each"])
      assert_equal({ "fetch_invoice_invoice" => { "output" => { "step" => @fetch.id, "file" => "invoice.json" } } }, config["inputs"])
      assert_equal [ @list.id, @fetch.id ].sort, node.depends_on_step_ids.sort
      assert_equal({ "x" => 400, "y" => 300 }, node.canvas_position)
      assert_equal result[:plan].collects.size, config["collect"].size
    end

    test "the originals are soft-deleted and their readers read the node's list" do
      result = extractor.call
      node = result[:node]

      assert_predicate @summarise.reload, :deleted?
      assert_equal "Report {{output:#{node.id}:run/summary.md.json}}", @report.reload.instructions
      assert_equal [ node.id ], @report.depends_on_step_ids
      assert_equal [ node.id, @fetch.id, @list.id, @approve.id, @send.id, @report.id ].sort, @workflow.steps.not_deleted.reload.pluck(:id).sort
      assert_equal "Summarise", Step.unscoped.find(@summarise.id).name
      assert_equal 2, @workflow.reload.current_version_number
    end

    test "a port binding and an action argument that read a selected output are repointed" do
      bound = create(:step, workflow: @workflow, name: "Bound", position: 31, kind: "action", depends_on_step_ids: [ @summarise.id ],
                            kind_config: rest_config("read", "output_name" => "bound.json",
                                                             "arguments" => { "doc" => "{{output:#{@summarise.id}:summary.md}}" }))

      node = extractor.call[:node]

      assert_equal({ "doc" => "{{output:#{node.id}:run/summary.md.json}}" }, bound.reload.kind_config["arguments"])
      assert_equal [ node.id ], bound.depends_on_step_ids
    end

    test "old step runs still resolve their step names" do
      run = WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :web)
      assert run.persisted?, run.errors.full_messages.to_sentence
      step_run = run.step_runs.find_by!(step_id: @summarise.id)

      extractor.call

      assert_equal "Summarise", step_run.reload.step.name
    end

    test "the parent still starts a run and the body starts with an item" do
      result = extractor.call

      run = WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :web)
      assert run.persisted?, run.errors.full_messages.to_sentence
      assert run.step_runs.exists?(step_id: result[:node].id)
      assert_not run.step_runs.exists?(step_id: @summarise.id)
      body_run = WorkflowService.enqueue(workflow: result[:body], project: @project, user: @user, source: :web,
                                         inputs: { "item" => { "id" => 7 }, "fetch_invoice_invoice" => { "n" => 1 } })
      assert body_run.persisted?, body_run.errors.full_messages.to_sentence
    end

    test "a name already taken rolls everything back" do
      create(:workflow, scope: @project, name: "Invoices / Per client")
      before = counts

      assert_raises(LoopExtractor::Invalid) { extractor.call }

      assert_equal before, counts
      assert_not @summarise.reload.deleted?
    end

    test "a failing check rolls the body and the node back" do
      body_existed = []
      RunWorkflowCheck.stubs(:verify!)
      RunWorkflowCheck.expects(:verify!).with { |wf| wf.id == @workflow.id && (body_existed << Workflow.exists?(name: "Invoices / Per client")) }
                      .raises(ActiveRecord::RecordInvalid.new(@report))

      assert_rolled_back { extractor.call }
      assert_equal [ true ], body_existed
      assert_not @summarise.reload.deleted?
    end

    test "an exception raised after the body is written rolls it back" do
      body_existed = []
      Actions::Governance.stubs(:verify!)
      Actions::Governance.expects(:verify!).with { |wf| wf.id == @workflow.id && (body_existed << Workflow.exists?(name: "Invoices / Per client")) }
                         .raises(ActiveRecord::StatementInvalid, "boom")

      before = counts
      assert_raises(ActiveRecord::StatementInvalid) { extractor.call }

      assert_equal [ true ], body_existed

      assert_equal before, counts
      assert_not @summarise.reload.deleted?
      assert_equal [ @report.id ], @workflow.steps.not_deleted.where("instructions LIKE ?", "Report {{output:#{@summarise.id}:%").pluck(:id)
    end

    test "a name taken by a concurrent create is refused with the name sentence" do
      RunWorkflowCheck.stubs(:verify!)
      RunWorkflowCheck.expects(:verify!).with { |wf| wf.id != @workflow.id }.raises(ActiveRecord::RecordNotUnique, "duplicate")

      before = counts
      error = assert_raises(LoopExtractor::Invalid) { extractor.call }

      assert_match(/A workflow named Invoices \/ Per client already exists/, error.message)
      assert_equal before, counts
    end

    test "the parent is locked before the plan reads its steps" do
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| queries << payload[:sql] }
      extractor.call
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
      lock = queries.index { |sql| sql.match?(/FROM "workflows".* FOR UPDATE/m) }
      read = queries.index { |sql| sql.match?(/FROM "steps".*"deleted_at" IS NULL/m) && sql.include?("ORDER BY") }
      assert lock, "the parent row was never locked"
      assert_operator lock, :<, read
    end

    test "the body keeps the parent's runner" do
      runner = create(:runner, company: @company)
      @workflow.update_columns(runner_id: runner.id)

      assert_equal runner.id, extractor.call[:body].reload.runner_id
    end

    test "a step that assumes an AWS role warns that the copy has another trust subject" do
      role = create(:aws_oidc_role, integration: create(:integration, :aws_oidc, company: @company, project: @project))
      @summarise.update!(aws_oidc_role_ids: [ role.id ])

      warnings = extractor.plan.warnings

      assert_includes warnings.join(" "), "Summarise assumes an AWS role"
      assert_match(/trust polic/, warnings.join(" "))
    end

    test "a reader whose sub-step reads a moved output is repointed" do
      reader = create(:sub_step, step: @report, name: "Cite", position: 1, instructions: "See {{output:#{@summarise.id}:summary.md}}")

      node = extractor.call[:node]

      assert_equal "See {{output:#{node.id}:run/summary.md.json}}", reader.reload.instructions
    end

    test "a move that leaves the body unable to start is refused, as the enqueue would" do
      @summarise.update!(input_asset_specs: [ { "name" => "invoice.json", "required" => true } ])
      assert_empty DataFlow::Check.for_workflow(@workflow, project: @project, run_input_asset_ids: [], **Triggers::OutputCatalog.check_options(@workflow)).errors
      before = counts

      error = assert_raises(LoopExtractor::Invalid) { extractor.call }

      assert_equal before, counts
      assert_match(/Summarise" requires invoice\.json/, error.message)
      assert_not @summarise.reload.deleted?
    end

    test "an error the parent already had does not stop the conversion" do
      create(:step, workflow: @workflow, name: "Broken", position: 40, depends_on_step_ids: [ @fetch.id ],
                    instructions: "Read {{output:#{@fetch.id}:nope.md}}")
      assert DataFlow::Check.for_workflow(@workflow, project: @project, run_input_asset_ids: [], **Triggers::OutputCatalog.check_options(@workflow)).errors.any?

      assert_nothing_raised { extractor.call }
    end

    test "a step deleted by someone else meanwhile is refused and nothing is created" do
      @summarise.soft_delete!

      assert_rolled_back { extractor.call }
    end

    test "two overlapping selections: the second is refused" do
      other = create(:step, workflow: @workflow, name: "Other", position: 22, instructions: "Other")
      extractor([ @summarise, other ]).call

      before = counts
      error = assert_raises(LoopExtractor::Invalid) { extractor(@summarise, name: "Again").call }

      assert_match(/are not in this workflow/, error.message)
      assert_equal before, counts
    end

    test "an actor who cannot run the body is refused" do
      CompanyMembership.where(user: @user, company: @company).update_all(role: "viewer")

      assert_rolled_back { extractor.call }
    end

    test "the flag off is refused" do
      with_feature(:workflow_control_nodes, false, company: @company) do
        assert_equal "Loops are not enabled for this company.", assert_raises(LoopExtractor::Invalid) { extractor.call }.message
      end
      assert_empty Workflow.where(name: "Invoices / Per client")
    end
  end
end
