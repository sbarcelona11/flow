# frozen_string_literal: true

require "test_helper"

class Templates::ValidatorV2Test < ActiveSupport::TestCase
  BINDINGS = {
    "metrics" => { "output" => { "step" => "kpis", "file" => "kpis.txt" } },
    "context" => { "context" => "period.last_month_start" }
  }.freeze

  V2 = {
    "format_version" => 2, "namespace" => "acme", "slug" => "monthly-report", "version" => 1, "name" => "Monthly report",
    "workflows" => [ {
      "key" => "monthly_report", "name" => "Monthly report",
      "run_inputs" => [ { "name" => "client", "label" => "Client", "type" => "aixle/string@1", "required" => true } ],
      "steps" => [
        { "key" => "ga4", "name" => "Fetch GA4", "kind" => "action",
          "kind_config" => { "target" => "http_request", "effect" => "read", "output_name" => "report.json",
                             "arguments" => { "url" => "https://example.com/report" } } },
        { "key" => "kpis", "name" => "Compute KPIs", "kind" => "action", "depends_on" => [ "ga4" ],
          "kind_config" => { "target" => "transform", "effect" => "read", "output_name" => "kpis.txt", "output_format" => "text",
                             "expression" => "{{output:ga4:report.json}}" } },
        { "key" => "write", "name" => "Write the KPI narrative", "kind" => "agent", "instructions" => "Write it.",
          "depends_on" => [ "kpis" ], "port_bindings" => BINDINGS,
          "composite" => { "ref" => "aixle/kpi-narrative@1", "instance" => "i1", "node" => "write" } },
        { "key" => "review", "name" => "Review the KPI narrative", "kind" => "approval", "depends_on" => [ "write" ],
          "port_bindings" => BINDINGS,
          "kind_config" => { "reviewer_placeholder" => { "label" => "Account manager", "required" => true } },
          "composite" => { "ref" => "aixle/kpi-narrative@1", "instance" => "i1", "node" => "review" } }
      ]
    } ],
    "triggers" => [ { "kind" => "schedule", "workflow" => "monthly_report", "cron" => "0 9 1 * *", "timezone" => "UTC" } ]
  }.freeze

  def definition = V2.deep_dup
  def steps(definition) = definition["workflows"][0]["steps"]
  def step(definition, key) = steps(definition).find { |entry| entry["key"] == key }
  def package(definition) = Templates::Package.new(definition: definition)
  def errors(definition) = Templates::Validator.new(package(definition), public_catalog: false).errors

  def bind(port, source, without_depends_on: false)
    definition.tap do |d|
      map = BINDINGS.deep_dup.merge(port => source)
      %w[write review].each { |key| step(d, key)["port_bindings"] = map }
      step(d, "write")["depends_on"] = [] if without_depends_on
    end
  end

  def drop_trigger = ->(d) { d.tap { d["triggers"] = [] } }

  def differ_on(key) = definition.tap { |d| step(d, key)["port_bindings"] = BINDINGS.merge("context" => { "literal" => "x" }) }

  def approval(kind_config:) = definition.tap { |d| step(d, "review")["kind_config"] = kind_config }

  def composite_ref(ref) = definition.tap { |d| step(d, "write")["composite"]["ref"] = ref }

  def placeholder_on(key) = definition.tap { |d| step(d, key)["kind_config"] = { "reviewer_placeholder" => { "label" => "x", "required" => true } } }

  def http_step(extra)
    definition.tap do |d|
      config = { "target" => "http_request", "effect" => "read", "arguments" => { "url" => "https://example.com/x" } }
      steps(d) << { "key" => "read", "name" => "Read", "kind" => "action", "kind_config" => config.merge(extra) }
    end
  end

  def run_inputs(list) = definition.tap { |d| d["workflows"][0]["run_inputs"] = list }

  def v1_with_reviewers
    Templates::Package.new(definition: {
      "format_version" => 1, "namespace" => "acme", "slug" => "x", "version" => 1, "name" => "X",
      "workflows" => [ { "key" => "w", "name" => "W", "steps" => [
        { "key" => "review", "name" => "Review", "kind" => "approval",
          "kind_config" => { "reviewers" => [ { "type" => "user", "id" => 1 } ] } }
      ] } ]
    })
  end

  test "a valid v2 package passes" do
    assert_empty errors(definition)
  end

  test "an instance whose steps carry no port bindings passes" do
    legacy = definition.tap { |d| %w[write review].each { |key| step(d, key).delete("port_bindings") } }
    assert_empty errors(legacy)
  end

  test "hostile v2 packages are refused" do
    {
      "reviewers" => [ approval(kind_config: { "reviewers" => [ { "type" => "user", "id" => 1 } ] }), "workflow monthly_report step review: a package can't name reviewers; use reviewer_placeholder" ],
      "foreign output" => [ bind("metrics", { "output" => { "step" => "other_wf_step", "file" => "x.txt" } }), "workflow monthly_report step write port_bindings: metrics reads step other_wf_step, which is not a step of this workflow" ],
      "context outside catalog" => [ bind("context", { "context" => "secrets.token" }), "workflow monthly_report step write port_bindings: context reads secrets.token, which neither a trigger of this workflow nor a run input provides" ],
      "period without schedule" => [ drop_trigger.(bind("context", { "context" => "period.last_month_start" })), "workflow monthly_report step write port_bindings: context reads period.last_month_start, which neither a trigger of this workflow nor a run input provides" ],
      "instance maps differ" => [ differ_on("review"), "workflow monthly_report instance i1: steps of one block must share the same port bindings" ],
      "unknown port" => [ bind("nope", { "literal" => "x" }), "workflow monthly_report step write port_bindings: aixle/kpi-narrative@1 has no input port nope" ],
      "unknown block" => [ composite_ref("acme/x@1"), "workflow monthly_report step write composite: block acme/x@1 is neither built in nor in this package" ],
      "placeholder off approval" => [ placeholder_on("write"), "workflow monthly_report step write: reviewer_placeholder belongs to an approval" ],
      "placeholder label" => [ approval(kind_config: { "reviewer_placeholder" => { "label" => "x" * 81, "required" => true } }), "workflow monthly_report step review: reviewer_placeholder label must be 1 to 80 characters" ],
      "secret on read a url" => [ http_step("secret_id" => 3), "/workflows/0/steps/4/kind_config/secret_id: object property at `/workflows/0/steps/4/kind_config/secret_id` is a disallowed additional property" ],
      "http url" => [ http_step("arguments" => { "url" => "http://example.com/x" }), "workflow monthly_report step read: Read a URL in a package must use an https URL with a host" ],
      "bad run input" => [ run_inputs([ { "name" => "Client", "label" => "C", "type" => "aixle/string@1", "required" => true } ]), "workflow monthly_report run_inputs: Client: the name must be lowercase like region" ]
    }.each do |label, (candidate, message)|
      assert_includes errors(candidate), message, label
    end
  end

  test "a v1 package with reviewers is refused too" do
    assert_includes Templates::Validator.new(v1_with_reviewers).errors, "workflow w step review: a package can't name reviewers; use reviewer_placeholder"
  end

  test "an output binding without creates_dependency still needs depends_on or is refused" do
    assert_includes errors(bind("metrics", { "output" => { "step" => "kpis", "file" => "kpis.txt" } }, without_depends_on: true)),
                    "workflow monthly_report step write port_bindings: metrics reads step kpis, which does not run before it"
  end

  test "an output binding that creates its dependency needs no depends_on" do
    source = { "output" => { "step" => "kpis", "file" => "kpis.txt" }, "creates_dependency" => true }

    assert_empty errors(bind("metrics", source, without_depends_on: true))
  end

  test "a Read a URL step takes the egress shape rules a step takes at install" do
    headers = http_step("arguments" => { "url" => "https://example.com/x", "headers" => { "Authorization" => "Bearer abc" } })
    query = http_step("arguments" => { "url" => "https://example.com/x", "query" => (1..21).to_h { |n| [ "p#{n}", "v" ] } })

    assert_includes errors(headers), "workflow monthly_report step read: header Authorization can't be set here; use the secret setting for credentials"
    assert_includes errors(query), "workflow monthly_report step read: #{Egress::RequestCheck::ENTRIES_MESSAGE}"
  end

  test "a transform expression reads outputs of upstream steps only" do
    unknown = definition.tap { |d| step(d, "kpis")["kind_config"]["expression"] = "{{output:ghost:x.json}}" }
    later = definition.tap { |d| step(d, "kpis")["kind_config"]["expression"] = "{{output:review:x.json}}" }
    undeclared = definition.tap { |d| step(d, "kpis")["kind_config"]["expression"] = "{{output:ga4:other.json}}" }

    assert_includes errors(unknown), "workflow monthly_report step kpis action expression: unknown key ghost"
    assert_includes errors(later), "workflow monthly_report step kpis action expression read x.json from step review, which does not run before it"
    assert_includes errors(undeclared), "workflow monthly_report step kpis action expression read other.json, which step ga4 does not declare as an output"
  end

  test "context bindings read run inputs, and webhook payload fields only with a webhook trigger" do
    run_input = bind("context", { "context" => "input.client" })
    payload = bind("context", { "context" => "webhook.payload.client" })
    with_webhook = payload.deep_dup.tap { |d| d["triggers"] = [ { "kind" => "webhook", "workflow" => "monthly_report" } ] }

    assert_empty errors(run_input)
    assert_includes errors(payload), "workflow monthly_report step write port_bindings: context reads webhook.payload.client, which neither a trigger of this workflow nor a run input provides"
    assert_empty errors(with_webhook)
    assert_empty errors(with_webhook.deep_dup.tap { |d| step(d, "write")["port_bindings"]["context"] = { "context" => "webhook.payload" }; step(d, "review")["port_bindings"] = step(d, "write")["port_bindings"] })
  end

  test "ports are checked against the manifest of a block the package brings" do
    fixture = Templates::Package.from_directory(Rails.root.join("test/fixtures/files/templates/acme-api"))
    entry = fixture.modules.find { |module_entry| module_entry["ref"] == "acme/list-clients@1" }
    candidate = bind("nope", { "literal" => "x" }).tap do |d|
      d["modules"] = [ entry ]
      step(d, "write")["composite"]["ref"] = "acme/list-clients@1"
    end
    messages = Templates::Validator.new(Templates::Package.new(definition: candidate, files: fixture.files.slice(entry["path"])), public_catalog: false).errors

    assert_includes messages, "workflow monthly_report step write port_bindings: acme/list-clients@1 has no input port nope"
    assert_not_includes messages.join, "neither built in"
  end

  test "a block of a required package is accepted, as the installer accepts it" do
    candidate = composite_ref("acme/summarize@1")
    candidate["requires"] = { "packages" => [ { "ref" => "partner/blocks@1", "digest" => "a" * 64 } ] }
    messages = errors(candidate)

    assert_not_includes messages.join, "neither built in"
    assert_not_includes messages.join, "has no input port"
  end

  test "a made-up built-in block is refused even when the package requires another package" do
    candidate = composite_ref("aixle/bogus@1")
    candidate["requires"] = { "packages" => [ { "ref" => "partner/blocks@1", "digest" => "a" * 64 } ] }

    assert_includes errors(candidate), "workflow monthly_report step write composite: block aixle/bogus@1 is neither built in nor in this package"
  end

  # ---- Condition, branches and Run a workflow ---------------------------------------------------------------------

  def body_workflow(key, steps: nil, run_inputs: nil)
    { "key" => key, "name" => key.capitalize,
      "run_inputs" => run_inputs || [ { "name" => "client", "label" => "Client", "type" => "aixle/string@1", "required" => true } ],
      "steps" => steps || [ { "key" => "write", "name" => "Write", "kind" => "agent", "instructions" => "Write it.",
                              "output_asset_specs" => [ { "name" => "report.md" } ] } ] }
  end

  def run_step(workflow: "report", **extra)
    config = { "workflow" => workflow, "inputs" => { "client" => { "context" => "input.client" } },
               "collect" => [ { "step_key" => "write", "output_name" => "report.md" } ] }.merge(extra.delete(:config).to_h)
    { "key" => "run", "name" => "Run report", "kind" => "run_workflow", "depends_on" => [ "check" ], "kind_config" => config }.merge(extra.stringify_keys)
  end

  def condition_step
    { "key" => "check", "name" => "Check", "kind" => "action", "depends_on" => [ "ga4" ],
      "kind_config" => { "target" => "condition", "effect" => "read", "output_name" => "condition.json", "expression" => "a",
                         "arguments" => { "a" => "{{output:ga4:report.json}}" } } }
  end

  def logic(run: run_step, bodies: [ body_workflow("report") ])
    definition.tap do |d|
      steps(d).concat([ condition_step, run ])
      d["workflows"].concat(bodies)
    end
  end

  def with_edges(map) = logic(run: run_step(branch_dependencies: map))

  test "a Condition, branch edges and a Run a workflow step by key are a valid package" do
    assert_empty errors(logic)
    assert_empty errors(with_edges("check" => "then"))
  end

  test "hostile logic nodes are refused" do
    nested_loop = logic(bodies: [ body_workflow("report", steps: [ { "key" => "write", "name" => "Write", "kind" => "agent", "instructions" => "x",
                                                                   "output_asset_specs" => [ { "name" => "report.md" } ] },
                                                                 { "key" => "again", "name" => "Again", "kind" => "run_workflow",
                                                                   "kind_config" => { "workflow" => "inner", "for_each" => { "items" => { "context" => "input.client" } } } } ]),
                                  body_workflow("inner") ])
    cycle = logic(bodies: [ body_workflow("report", steps: [ { "key" => "write", "name" => "Write", "kind" => "agent", "instructions" => "x",
                                                              "output_asset_specs" => [ { "name" => "report.md" } ] },
                                                            { "key" => "back", "name" => "Back", "kind" => "run_workflow",
                                                              "kind_config" => { "workflow" => "monthly_report", "inputs" => { "client" => { "literal" => "x" } } } } ]) ])
    {
      "body not in the package" => [ logic(run: run_step(workflow: "ghost"), bodies: []), "workflow monthly_report step run: runs workflow ghost, which is not in this package" ],
      "a For each can't be nested" => [ nested_loop, "workflow report step again: inner repeats another workflow itself; a For each can't be nested" ],
      "two workflows run each other" => [ cycle, "workflows monthly_report and report run each other" ],
      "an edge from a step that is not a Condition" => [ with_edges("ga4" => "then"), "workflow monthly_report step run branch_dependencies: ga4 is not a Condition of this workflow" ],
      "an edge from an unknown step" => [ with_edges("ghost" => "else"), "workflow monthly_report step run branch_dependencies: ghost is not a Condition of this workflow" ]
    }.each do |label, (candidate, message)|
      assert_includes errors(candidate), message, label
    end
  end

  test "a workflow can't run itself" do
    own = logic(run: run_step(workflow: "monthly_report", config: { "inputs" => { "client" => { "literal" => "x" } }, "collect" => [] }), bodies: [])

    assert_includes errors(own), "workflow monthly_report step run: monthly_report can't run itself"
  end

  test "a chain of three workflows is refused at validate time" do
    calls = ->(target) { [ { "key" => "call", "name" => "Call", "kind" => "run_workflow", "kind_config" => { "workflow" => target } } ] }
    chain = [ body_workflow("middle", steps: calls.("deep"), run_inputs: []),
              body_workflow("deep", steps: calls.("leaf"), run_inputs: []),
              body_workflow("leaf", steps: [ { "key" => "x", "name" => "X", "kind" => "agent", "instructions" => "x" } ], run_inputs: []) ]
    candidate = logic(run: run_step(workflow: "middle", config: { "inputs" => {}, "collect" => [] }), bodies: chain)

    assert_includes errors(candidate), "workflow monthly_report step run: #{Workflows::RunWorkflowCheck::DEPTH}"
  end

  test "a branch edge needs the step to depend on its Condition" do
    candidate = with_edges("check" => "then").tap { |d| step(d, "run")["depends_on"] = [ "ga4" ] }

    assert_includes errors(candidate), "workflow monthly_report step run branch_dependencies: check must also be in depends_on"
  end

  test "a branch edge is then or else, by step key" do
    assert_not_empty errors(with_edges("check" => "maybe"))
    assert_not_empty errors(with_edges(7 => "then"))
    assert_not_empty errors(with_edges("Check Step" => "then"))
  end

  test "run inputs and collected outputs are checked against the body in the package" do
    {
      "unknown input" => [ run_step(config: { "inputs" => { "client" => { "literal" => "x" }, "nope" => { "literal" => "x" } } }), "workflow monthly_report step run inputs: Report has no run input named nope" ],
      "missing required input" => [ run_step(config: { "inputs" => {} }), "workflow monthly_report step run inputs: Report needs a value for the run input client" ],
      "unknown step" => [ run_step(config: { "inputs" => { "client" => { "output" => { "step" => "ghost", "file" => "x.txt" } } } }), "workflow monthly_report step run inputs: client reads step ghost, which is not a step of this workflow" ],
      "step that does not run before" => [ run_step(config: { "inputs" => { "client" => { "output" => { "step" => "run", "file" => "x.txt" } } } }), "workflow monthly_report step run inputs: client reads step run, which does not run before it" ],
      "creates_dependency does not make a step upstream" => [ run_step(config: { "inputs" => { "client" => { "output" => { "step" => "run", "file" => "x.txt" }, "creates_dependency" => true } } }), "workflow monthly_report step run inputs: client reads step run, which does not run before it" ],
      "context outside the catalog" => [ run_step(config: { "inputs" => { "client" => { "context" => "secrets.token" } } }), "workflow monthly_report step run inputs: client reads secrets.token, which neither a trigger of this workflow nor a run input provides" ],
      "collect from a step the body lacks" => [ run_step(config: { "collect" => [ { "step_key" => "ghost", "output_name" => "report.md" } ] }), "workflow monthly_report step run collect: Report has no step ghost" ]
    }.each do |label, (step, message)|
      assert_includes errors(logic(run: step)), message, label
    end
  end

  test "a workflow id in place of a key is refused by the schema" do
    candidate = logic(run: run_step(config: { "workflow" => 12 }))

    assert_not_empty errors(candidate)
  end

  test "a v1 package can't carry the new kind, a Condition or a branch edge" do
    {
      "kind" => { "key" => "run", "name" => "Run", "kind" => "run_workflow", "kind_config" => { "workflow" => "w" } },
      "branch" => { "key" => "run", "name" => "Run", "instructions" => "x", "branch_dependencies" => { "a" => "then" } },
      "condition" => { "key" => "run", "name" => "Run", "kind" => "action",
                       "kind_config" => { "target" => "condition", "effect" => "read", "expression" => "a" } }
    }.each do |label, entry|
      v1 = Templates::Package.new(definition: { "format_version" => 1, "namespace" => "acme", "slug" => "x", "version" => 1, "name" => "X",
                                                "workflows" => [ { "key" => "w", "name" => "W", "steps" => [ entry ] } ] })
      assert_not_empty Templates::Validator.new(v1).errors, label
    end
  end

  # ---- the validator is as strict as the install -----------------------------------------------------------------

  def number_body = body_workflow("report", run_inputs: [ { "name" => "client", "label" => "Client", "type" => "aixle/number@1", "required" => true } ])

  def condition_with(**config)
    candidate = logic
    step(candidate, "check")["kind_config"].merge!(config.stringify_keys)
    candidate
  end

  test "a Run a workflow step is held to what Step and Versions check" do
    {
      "undeclared collect output" => [ logic(run: run_step(config: { "collect" => [ { "step_key" => "write", "output_name" => "nope.md" } ] })),
                                       "workflow monthly_report step run collect: Report has no output nope.md on step write" ],
      "duplicate collect output" => [ logic(run: run_step(config: { "collect" => [ { "step_key" => "write", "output_name" => "report.md" }, { "step_key" => "write", "output_name" => "report.md" } ] })),
                                      "workflow monthly_report step run collect: names report.md twice" ],
      "unsafe collect output" => [ logic(run: run_step(config: { "collect" => [ { "step_key" => "write", "output_name" => "../x" } ] })),
                                   "workflow monthly_report step run collect: output_name ../x must be a plain relative file name" ],
      "unsafe output name" => [ logic(run: run_step(config: { "output_name" => "/etc/x" })),
                                "workflow monthly_report step run: output_name must be a plain relative file name" ],
      "literal of the wrong type" => [ logic(run: run_step(config: { "inputs" => { "client" => { "literal" => "abc" } } }), bodies: [ number_body ]),
                                       "workflow monthly_report step run inputs: client must be a number" ],
      "for each with a bad key expression" => [ logic(run: run_step(config: { "for_each" => { "items" => { "context" => "input.client" }, "item_key" => "a[" } })),
                                                "workflow monthly_report step run: For each item_key: The expression can't be read at character 3: type missmatch." ]
    }.each do |label, (candidate, message)|
      assert_includes errors(candidate), message, label
    end
  end

  # ---- For each: the validator is as strict as Step ---------------------------------------------------------------

  def item_body(type: "aixle/record@1", name: "item") = body_workflow("report", run_inputs: [ { "name" => name, "label" => "Item", "type" => type, "required" => true } ])

  def loop_package(settings = {}, body: item_body, config: {})
    items = { "output" => { "step" => "ga4", "file" => "report.json" } }
    logic(run: run_step(config: { "for_each" => { "items" => items }.merge(settings), "inputs" => {}, "collect" => [] }.merge(config)), bodies: [ body ])
  end

  test "a For each by step key is a valid package" do
    assert_empty errors(loop_package)
    assert_empty errors(loop_package({ "items" => { "context" => "input.client" }, "item_key" => "id", "max_items" => 100, "max_parallel" => 10, "on_item_failure" => "fail_fast" }))
    assert_includes errors(loop_package({}, body: item_body(type: "aixle/string@1"))),
                    "workflow monthly_report step run: The workflow you repeat needs a run input named item that takes a record."
  end

  test "a For each can't collect an output called items, but a single Run a workflow can" do
    collect = { "collect" => [ { "step_key" => "write", "output_name" => "items" } ] }
    assert_includes errors(loop_package({}, config: collect)),
                    "workflow monthly_report step run collect: can't name an output items: its list would be called items.json"
    assert_not_includes errors(logic(run: run_step(config: collect))).join, "can't name an output items"
  end

  test "the settings of a For each are held to the model's rules, by the schema or by the checks behind it" do
    {
      "max_items 0" => { "max_items" => 0 },
      "max_items 101" => { "max_items" => 101 },
      "max_parallel 0" => { "max_parallel" => 0 },
      "max_parallel 11" => { "max_parallel" => 11 },
      "on_item_failure" => { "on_item_failure" => "ignore" },
      "item_key too long" => { "item_key" => "x" * 257 },
      "item_key blank" => { "item_key" => "" },
      "unknown setting" => { "extra" => 1 },
      "no list" => { "items" => nil },
      "typed text" => { "items" => { "literal" => "a" } },
      "creates_dependency" => { "items" => { "context" => "input.client", "creates_dependency" => true } },
      "not a .json file" => { "items" => { "output" => { "step" => "ga4", "file" => "report.txt" } } }
    }.each do |label, settings|
      assert_not_empty errors(loop_package(settings)), label
    end
  end

  test "what the schema can't say is checked by the shared rules with the model's wording" do
    messages = errors(loop_package({ "item_key" => "a[" }))

    assert(messages.any? { |message| message.start_with?("workflow monthly_report step run: For each item_key: The expression can't be read") }, messages.inspect)
    assert_equal [ "For each items must read a .json file" ], Workflows::ForEach.errors({ "items" => { "output" => { "step" => "ga4", "file" => "x.txt" } } }, package: true)
  end

  test "the body of a For each needs an item input that takes a record, and the step can't set it" do
    sentence = "workflow monthly_report step run: The workflow you repeat needs a run input named item that takes a record."
    assert_includes errors(loop_package({}, body: item_body(name: "row"))), sentence
    assert_includes errors(loop_package({}, body: item_body(type: "aixle/integer@1"))), sentence
    assert_includes errors(loop_package({}, config: { "inputs" => { "item" => { "literal" => "x" } } })),
                    "workflow monthly_report step run: inputs: item is filled in for each item by the For each, so it can't be set here"
    assert_empty errors(loop_package({}, config: { "inputs" => {} }))
  end

  test "the list of a For each must come from a step that runs before it or a context key the workflow provides" do
    {
      "unknown step" => [ { "items" => { "output" => { "step" => "ghost", "file" => "a.json" } } }, "workflow monthly_report step run for_each: items reads step ghost, which is not a step of this workflow" ],
      "a step that does not run before" => [ { "items" => { "output" => { "step" => "run", "file" => "a.json" } } }, "workflow monthly_report step run for_each: items reads step run, which does not run before it" ],
      "context outside the catalog" => [ { "items" => { "context" => "secrets.token" } }, "workflow monthly_report step run for_each: items reads secrets.token, which neither a trigger of this workflow nor a run input provides" ]
    }.each do |label, (settings, message)|
      assert_includes errors(loop_package(settings)), message, label
    end
  end

  test "the schema keeps a step id and a bare value out of the list" do
    numeric = { "items" => { "output" => { "step" => 12, "file" => "report.json" } } }
    text = { "items" => "report" }

    assert_not_empty errors(loop_package(numeric))
    assert_not_empty errors(loop_package(text))
    assert_not_empty errors(loop_package({ "max_items" => "5" }))
    assert_not_empty errors(loop_package({ "items" => { "output" => { "step" => "ga4", "file" => "report.txt" } } }))
  end

  test "a collected output the body step declares passes, even a default one" do
    body = body_workflow("report", steps: [ { "key" => "write", "name" => "Write", "kind" => "action",
                                              "kind_config" => { "target" => "condition", "effect" => "read", "expression" => "a", "arguments" => {} } } ])

    assert_empty errors(logic(run: run_step(config: { "collect" => [ { "step_key" => "write", "output_name" => "condition.json" } ] }), bodies: [ body ]))
  end

  test "a Condition is held to what Step checks" do
    {
      "output name" => [ condition_with(output_name: "a.txt"), "workflow monthly_report step check: output_name must end in .json for a condition" ],
      "expression" => [ condition_with(expression: "foo bar"), "workflow monthly_report step check: The expression can't be read at character 5: " ],
      "blank expression" => [ condition_with(expression: "  "), "workflow monthly_report step check: expression is required" ],
      "argument names" => [ condition_with(arguments: { "Rows" => "x" }), "workflow monthly_report step check: input names must be lowercase words like rows or region" ]
    }.each do |label, (candidate, message)|
      assert(errors(candidate).any? { |error| error.start_with?(message) }, label)
    end
  end

  def governed(effect, depends_on:, branches:)
    logic.tap do |d|
      steps(d).concat([
        { "key" => "left", "name" => "Left", "kind" => "agent", "instructions" => "x", "depends_on" => [ "check" ], "branch_dependencies" => { "check" => "then" } },
        { "key" => "right", "name" => "Right", "kind" => "agent", "instructions" => "x", "depends_on" => [ "check" ], "branch_dependencies" => { "check" => "else" } },
        { "key" => "ok", "name" => "OK", "kind" => "approval", "depends_on" => depends_on.first },
        { "key" => "push", "name" => "Push", "kind" => "action", "depends_on" => depends_on.last, "branch_dependencies" => branches,
          "kind_config" => { "target" => "transform", "effect" => effect, "output_name" => "p.txt", "output_format" => "text", "expression" => "a" } }
      ])
    end
  end

  test "a send behind an approval that follows both branches of a Condition passes" do
    after_join = governed("send", depends_on: [ %w[left right], %w[ok] ], branches: {})

    assert_not_includes errors(after_join).join, "can't run after both branches"
    assert_not_includes errors(after_join).join, "same branch"
  end

  test "a send after both branches of a Condition without an approval after them is refused" do
    both = governed("send", depends_on: [ %w[ga4], %w[left right ok] ], branches: {})

    assert_includes errors(both), "workflow monthly_report step push: A send action can't run after both branches of Check unless it is behind an approval that follows them: put it on one branch, or make it depend on an approval that follows the join."
  end

  test "a send whose approval is not on its branch is refused" do
    apart = governed("irreversible", depends_on: [ %w[ga4], %w[ok check] ], branches: { "check" => "else" })

    assert_includes errors(apart), "workflow monthly_report step push: An irreversible action and its approval must be on the same branch of Check, or the approval must come before it."
  end

  test "a send behind its own approval on one branch passes" do
    one = governed("send", depends_on: [ %w[left], %w[ok] ], branches: {})

    assert_not_includes errors(one).join, "can't run after both branches"
    assert_not_includes errors(one).join, "same branch"
  end

  test "a cycle of three is reported as the cycle" do
    link = ->(from_key, to) { body_workflow(from_key, run_inputs: [], steps: [ { "key" => "go", "name" => "Go", "kind" => "run_workflow", "kind_config" => { "workflow" => to } } ]) }
    candidate = logic(run: run_step(workflow: "a", config: { "inputs" => {}, "collect" => [] }), bodies: [ link.("a", "b"), link.("b", "c"), link.("c", "a") ])

    messages = errors(candidate)

    assert_equal [ "workflows a, b and c run each other in a cycle" ], messages.grep(/cycle|each other/)
    assert_not(messages.any? { |message| message.match?(/\Aworkflows \w+ and \w+ run each other\z/) })
  end
end
