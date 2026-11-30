# frozen_string_literal: true

require "test_helper"

class Templates::ValidatorTest < ActiveSupport::TestCase
  FIXTURE = Rails.root.join("test/fixtures/files/templates/dev-team-sdlc")

  def package(files: nil)
    base = Templates::Package.from_directory(FIXTURE)
    definition = base.definition.deep_dup
    yield definition if block_given?
    Templates::Package.new(definition: definition, files: files || base.files)
  end

  def errors_for(...) = Templates::Validator.new(package(...)).errors

  test "the full-featured fixture is valid and is a project template" do
    assert_empty errors_for
    assert_equal "project", package.kind
  end

  test "a step's canvas position outside the model's bounds is refused by the validator" do
    ok = errors_for { |d| d["workflows"][0]["steps"][0]["canvas_position"] = { "x" => 100_000, "y" => -100_000 } }
    bad = errors_for { |d| d["workflows"][0]["steps"][0]["canvas_position"] = { "x" => 500_000, "y" => 0 } }

    assert_empty ok
    assert_predicate bad, :any?
  end

  test "a v1 package with port_bindings is still refused" do
    errors = errors_for { |d| d["workflows"][0]["steps"][0]["port_bindings"] = { "a" => { "literal" => "x" } } }

    assert_includes errors, "workflow #{package.definition['workflows'][0]['key']} step #{package.definition['workflows'][0]['steps'][0]['key']} port_bindings: a package can't carry port bindings; write the value into the step's text instead"
  end

  test "run input defaults take install questions" do
    declare = lambda do |d|
      d["inputs"] = (d["inputs"] || []) + [ { "key" => "ga4_property", "type" => "string", "label" => "GA4 property" } ]
      d["workflows"][0]["run_inputs"] = [ { "name" => "p", "label" => "P", "type" => "aixle/string@1", "required" => false, "default" => "x" } ]
    end

    assert_empty errors_for { |d| declare.(d); d["format_version"] = 2; d["workflows"][0]["run_inputs"][0]["default"] = "{{inputs.ga4_property}}" }
    assert_includes errors_for { |d| declare.(d); d["format_version"] = 2; d["workflows"][0]["run_inputs"][0]["label"] = "{{inputs.ga4_property}}" },
                    "workflows.0.run_inputs.0.label: {{inputs.*}} is not substituted in this field"
  end

  test "a step's composite provenance is an optional bounded object" do
    good = { "ref" => "local/flow@1", "instance" => "0b6f5a52-3c1e-4c5e-9d3b-6f1c2a7e8d90", "node" => "build" }
    assert_empty errors_for { |d| d["workflows"][0]["steps"][0]["composite"] = good }
    [ good.merge("ref" => "x" * 129), good.merge("extra" => 1), good.except("node"), "local/flow@1" ].each do |bad|
      assert_predicate errors_for { |d| d["workflows"][0]["steps"][0]["composite"] = bad }, :any?, bad.inspect
    end
  end

  test "a workflow's and a step's budget cap is an integer from 1 to 1 000 000 in the schema" do
    ok = errors_for { |d| d["workflows"][0]["budget_cents"] = 1_000_000; d["workflows"][0]["steps"][0]["budget_cents"] = 1 }
    [ 0, 1_000_001, 1.5, 5.0, "5" ].each do |bad|
      assert_predicate errors_for { |d| d["workflows"][0]["budget_cents"] = bad }, :any?, bad.inspect
      assert_predicate errors_for { |d| d["workflows"][0]["steps"][0]["budget_cents"] = bad }, :any?, bad.inspect
    end

    assert_empty ok
  end

  test "the kind follows the most encompassing section present" do
    base = { "format_version" => 1, "namespace" => "acme", "slug" => "x", "version" => 1, "name" => "X" }
    agent = { "key" => "a", "name" => "a", "title" => "A", "persona" => "P." }
    server = { "key" => "s", "custom" => { "name" => "S", "transport" => "http", "url" => "https://mcp.example.com" } }

    assert_equal "agent", Templates::Package.new(definition: base.merge("agents" => [ agent ], "mcp_servers" => [ server ])).kind
    assert_equal "skill", package { |d| d.slice!("format_version", "namespace", "slug", "version", "name", "skills") }.kind
    assert_equal "connector", Templates::Package.new(definition: base.merge("mcp_servers" => [ server ])).kind
  end

  test "a template that installs nothing is refused" do
    empty = Templates::Package.new(definition: { "format_version" => 1, "namespace" => "acme", "slug" => "x", "version" => 1, "name" => "X" })

    assert_includes Templates::Validator.new(empty).errors,
                    "the template installs nothing — add at least one agent, skill, server, tool, board or workflow"
  end

  test "validate! raises with every error listed" do
    error = assert_raises(Templates::Validator::InvalidPackage) do
      Templates::Validator.validate!(package { |d| d.delete("slug") })
    end
    assert_match(/slug/, error.message)
  end

  test "schema errors come with a pointer and stop the semantic checks" do
    errors = errors_for { |d| d["surprise"] = true }

    assert_equal 1, errors.size
    assert_match(%r{\A/surprise: .*disallowed additional property}, errors.first)
  end

  test "a template may require only an integration a user can connect, or a tracker" do
    [ *Integration::CONNECTABLE_PROVIDERS, Trackers::CAPABILITY ].each do |provider|
      errors = errors_for do |d|
        d["requires"]["integrations"] = [ provider ]
        d["tools"].first["requires_integration"] = provider
      end
      assert_empty errors, provider
    end

    errors = errors_for do |d|
      d["requires"]["integrations"] = [ "trello" ]
      d["tools"].first["requires_integration"] = "trello"
    end
    assert_match(%r{/requires/integrations/0}, errors.join)
    assert_match(%r{/tools/0/requires_integration}, errors.join)
  end

  test "a docker image without a digest is refused" do
    errors = errors_for { |d| d["tools"].first["docker_image"] = "ghcr.io/acme/runner:latest" }
    assert_match(%r{/tools/0}, errors.join)
  end

  test "references between sections must resolve" do
    errors = errors_for do |d|
      step = d["workflows"].first["steps"].first
      step["agent"] = "ghost"
      step["skills"] = [ "missing_skill" ]
      d["workflows"].first["base"]["repositories"] = [ "other_repo" ]
      d["triggers"].first["column"] = "nowhere"
    end

    assert_includes errors, "workflow delivery step design agent: unknown key ghost"
    assert_includes errors, "workflow delivery step design skills: unknown key missing_skill"
    assert_includes errors, "workflow delivery base.repositories: unknown key other_repo"
    assert_includes errors, "triggers[0] column: unknown key nowhere"
  end

  test "a chat trigger names its messenger" do
    workflow = package.definition["workflows"].first["key"]
    errors = errors_for do |d|
      d["triggers"] = [ { "kind" => "chat", "workflow" => workflow },
                        { "kind" => "chat", "workflow" => workflow, "chat_provider" => "teams" } ]
    end

    assert_equal [ "triggers[0]: a chat trigger needs chat_provider" ], errors.grep(/triggers/)
  end

  test "an action step names its server and tool by package key and needs an approval for a side effect" do
    errors = errors_for do |d|
      d["workflows"].first["steps"] += [
        { "key" => "gate", "name" => "Gate", "kind" => "approval", "kind_config" => { "timeout_seconds" => 3600 } },
        { "key" => "notify", "name" => "Notify", "kind" => "action", "depends_on" => [ "gate" ],
          "kind_config" => { "target" => "mcp_tool", "mcp_server" => "sentry", "tool" => "notify", "effect" => "send" } },
        { "key" => "test", "name" => "Test", "kind" => "action",
          "kind_config" => { "target" => "wrapper", "tool" => "run_tests", "effect" => "write" } },
        { "key" => "ghost", "name" => "Ghost", "kind" => "action", "depends_on" => [ "design" ],
          "kind_config" => { "target" => "mcp_tool", "mcp_server" => "nowhere", "tool" => "x", "effect" => "irreversible" } },
        { "key" => "lost", "name" => "Lost", "kind" => "action",
          "kind_config" => { "target" => "wrapper", "tool" => "missing", "effect" => "write" } }
      ]
    end

    assert_equal [ "workflow delivery step ghost action server: unknown key nowhere",
                   "workflow delivery step ghost: An irreversible action must run after an approval step that stops the run when no one approves.",
                   "workflow delivery step lost action tool: unknown key missing" ], errors.grep(/ghost|lost|notify|step test/)
  end

  test "an approval that is skipped on timeout or on rejection does not let a send action through" do
    errors = errors_for do |d|
      d["workflows"].first["steps"] += [
        { "key" => "lax", "name" => "Lax", "kind" => "approval", "kind_config" => { "timeout_seconds" => 3600, "on_timeout" => "skip" } },
        { "key" => "soft", "name" => "Soft", "kind" => "approval", "on_failure" => "skip", "kind_config" => { "timeout_seconds" => 3600 } },
        { "key" => "notify", "name" => "Notify", "kind" => "action", "depends_on" => %w[lax soft],
          "kind_config" => { "target" => "mcp_tool", "mcp_server" => "sentry", "tool" => "notify", "effect" => "send" } }
      ]
    end

    assert_equal [ "workflow delivery step notify: A send action must run after an approval step that stops the run when no one approves." ],
                 errors.grep(/notify/)
  end

  test "an approval step may allow editing, and revisions from 0 to 5" do
    approval = lambda { |config, deps = [ "implement" ]|
      lambda { |d|
        d["workflows"].first["steps"] << { "key" => "gate", "name" => "Gate", "kind" => "approval", "kind_config" => config,
                                           "depends_on" => deps }
      }
    }

    assert_empty errors_for(&approval.call({ "timeout_seconds" => 3600, "allow_edit" => true, "max_revisions" => 0 }))
    assert_empty errors_for(&approval.call({ "max_revisions" => 5 }))
    assert_predicate errors_for(&approval.call({ "allow_edit" => "yes" })), :any?
    [ 6, -1, "2" ].each do |bad|
      assert errors_for(&approval.call({ "max_revisions" => bad })).any? { |e| e.include?("max_revisions") }, bad.inspect
    end
  end

  test "an approval that allows revisions needs one agent dependency that only it waits on, and that is never skipped for existing outputs" do
    gate = ->(deps) { { "key" => "gate", "name" => "Gate", "kind" => "approval", "kind_config" => { "max_revisions" => 1 }, "depends_on" => deps } }

    two = errors_for { |d| d["workflows"].first["steps"] << gate.call(%w[design implement]) }
    shared = errors_for { |d| d["workflows"].first["steps"] << gate.call(%w[design]) }
    skipped = errors_for do |d|
      d["workflows"].first["steps"].find { |s| s["key"] == "implement" }["skip_policy"] = "if_outputs_exist"
      d["workflows"].first["steps"] << gate.call(%w[implement])
    end

    assert two.any? { |e| e.include?("step gate") && e.include?("exactly one agent step") }, two.inspect
    assert shared.any? { |e| e.include?("only step that waits on") }, shared.inspect
    assert skipped.any? { |e| e.include?("if_outputs_exist") }, skipped.inspect
  end

  test "an action step may not carry a database id" do
    errors = errors_for do |d|
      d["workflows"].first["steps"] << { "key" => "raw", "name" => "Raw", "kind" => "action",
                                         "kind_config" => { "target" => "mcp_tool", "mcp_server_id" => 7, "tool" => "x",
                                                            "effect" => "read" } }
    end

    assert errors.any? { |error| error.include?("/workflows/0/steps/2/kind_config") }, errors.inspect
  end

  test "a REST action step names its connector and operation, never a tool" do
    errors = errors_for do |d|
      d["workflows"].first["steps"] << { "key" => "rest", "name" => "Rest", "kind" => "action",
                                         "kind_config" => { "target" => "rest_operation", "tool" => "charge",
                                                            "effect" => "write" } }
    end

    assert errors.any? { |error| error.include?("/workflows/0/steps/2/kind_config") }, errors.inspect
  end

  test "a cycle in depends_on is refused" do
    errors = errors_for { |d| d["workflows"].first["steps"].first["depends_on"] = [ "implement" ] }
    assert_includes errors, "workflow delivery: depends_on has a cycle"
  end

  test "duplicate keys are refused" do
    errors = errors_for { |d| d["agents"] << d["agents"].first.dup }
    assert_includes errors, "agents: duplicate key architect"
  end

  test "a config item that is used but never declared is refused" do
    errors = errors_for { |d| d["mcp_servers"].last["custom"]["headers"]["X-Region"] = "config_item:SENTRY_REGION" }
    assert_includes errors, "config item SENTRY_REGION is used but not declared in variables or requires.secrets"
  end

  test "a literal MCP header value is refused, even a harmless-looking one" do
    errors = errors_for { |d| d["mcp_servers"].last["custom"]["headers"]["Authorization"] = "Bearer sk-live-123" }
    assert(errors.any? { |e| e.include?("headers.Authorization: must be a config_item:NAME reference") })
  end

  test "an auth-scheme prefix in front of a reference is allowed" do
    assert_empty(errors_for { |d| d["mcp_servers"].last["custom"]["headers"]["Authorization"] = "Bearer config_item:SENTRY_ORG" })
  end

  test "a stdio launch line must meet the rules a server row is written with" do
    errors = lambda do |command, args = nil|
      errors_for do |d|
        d["mcp_servers"] << { "key" => "files",
                              "custom" => { "name" => "Files", "transport" => "stdio", "command" => command, "args" => args }.compact }
      end
    end

    assert_equal [ "mcp server Files command: must pin @acme/files-mcp to an exact version (name@1.2.3) — " \
                   "unpinned, every session installs whatever was released last" ],
                 errors.call("npx", [ "@acme/files-mcp" ])
    assert_equal [ "mcp server Files command: cannot use shell operators — the process is launched directly, without a shell" ],
                 errors.call("npx @acme/files-mcp@1.4.0 | tee files.log")
    assert_empty errors.call("npx", [ "@acme/files-mcp@1.4.0" ])
    assert_empty errors.call("npx", [ "@acme/files-mcp", "--branch", "{{inputs.default_branch}}" ]),
                 "a line that takes an install input is checked at install"
  end

  test "validates without the database, which the catalog repository's CI does not have" do
    errors = assert_no_queries do
      errors_for do |d|
        d["mcp_servers"] << { "key" => "files",
                              "custom" => { "name" => "Files", "transport" => "stdio", "command" => "npx @acme/files-mcp" } }
      end
    end

    assert_equal [ "mcp server Files command: must pin @acme/files-mcp to an exact version (name@1.2.3) — " \
                   "unpinned, every session installs whatever was released last" ], errors
  end

  test "inputs must be declared and may only appear in substituted fields" do
    errors = errors_for do |d|
      d["agents"].first["persona"] = "Speaks {{inputs.tone}}."
      d["workflows"].first["name"] = "Delivery {{inputs.default_branch}}"
    end

    assert_includes errors, "agents.0.persona: unknown input tone"
    assert_includes errors, "workflows.0.name: {{inputs.*}} is not substituted in this field"
  end

  test "a select input's default must be one of its options" do
    errors = errors_for { |d| d["inputs"].last["default"] = "French" }
    assert_includes errors, "input review_language: default is not one of its options"
  end

  test "a snapshot that does not match its hash is refused" do
    files = Templates::Package.from_directory(FIXTURE).files.merge("snapshots/skills/code-review.md" => "tampered")
    assert_includes errors_for(files: files), "file snapshots/skills/code-review.md does not match its sha256"
  end

  test "an authored SKILL.md must parse and carry a valid name" do
    files = Templates::Package.from_directory(FIXTURE).files.merge(
      "skills/house-style/SKILL.md" => "---\nname: House Style\ndescription: Rules.\n---\n\nBody.\n"
    )

    assert_includes errors_for(files: files),
                    'skills/house-style/SKILL.md: name "House Style" must be lowercase words joined by dashes'
    assert(errors_for(files: files.merge("skills/house-style/SKILL.md" => "no frontmatter")).any? { |e| e.include?("frontmatter") })
  end

  test "a connector must name a target in its snapshot, with its package release pinned" do
    files = Templates::Package.from_directory(FIXTURE).files
    manifest = JSON.parse(files["snapshots/connectors/remote.json"])
    manifest["targets"] << { "id" => "package:npm:x", "kind" => "package", "supported" => true, "version_pinned" => false }
    unpinned = files.merge("snapshots/connectors/remote.json" => JSON.generate(manifest))
    retarget = lambda do |target|
      lambda do |d|
        server = d["mcp_servers"].first["connector"]
        server["target"] = target
        server["manifest"]["sha256"] = Digest::SHA256.hexdigest(unpinned["snapshots/connectors/remote.json"])
      end
    end

    assert_includes errors_for(files: unpinned, &retarget.call("nowhere")), "connector linear: target nowhere is not in its manifest"
    assert(errors_for(files: unpinned, &retarget.call("package:npm:x")).any? { |e| e.include?("release is not pinned") })
  end

  test "an asset name that could leave the assets directory is refused" do
    errors = errors_for { |d| d["assets"].first["name"] = "../../root/.bashrc" }

    assert(errors.any? { |e| e.start_with?("asset ") && e.include?("../../root/.bashrc") }, errors.inspect)
    assert_empty(errors_for { |d| d["assets"].first["name"] = "guides/standards.md" })
  end

  test "a referenced file missing from the package is refused" do
    files = Templates::Package.from_directory(FIXTURE).files.except("assets/coding-standards.md")
    assert_includes errors_for(files: files), "file assets/coding-standards.md is referenced but missing from the package"
  end

  # Steps take their runtimes from config/agent_runtimes.json; a runtime missing here
  # makes a workflow exported with it fail validation.
  test "the template schema's runtimes are the registry's" do
    Templates::Package::SCHEMA_PATHS.each_value do |path|
      runtimes = JSON.parse(path.read).dig("properties", "workflows", "items", "properties", "steps", "items", "properties",
                                           "required_agent_runtime", "enum")

      assert_equal AgentRuntime.ids.sort, runtimes.sort, path.basename.to_s
    end
  end

  test "a step's reasoning effort needs its preferred model and runtime" do
    without_model = package do |definition|
      definition["workflows"].first["steps"].first.merge!("required_agent_runtime" => "kiro_cli",
                                                          "reasoning_effort" => "high")
    end
    assert_not_empty Templates::Validator.new(without_model).errors

    complete = package do |definition|
      definition["workflows"].first["steps"].first.merge!("required_agent_runtime" => "kiro_cli",
                                                          "preferred_model" => "claude-opus-5.5",
                                                          "reasoning_effort" => "high")
    end
    assert_empty Templates::Validator.new(complete).errors
  end

  test "a step's reasoning effort must be one its runtime takes" do
    workflow = package.definition["workflows"].first
    label = "workflow #{workflow['key']} step #{workflow['steps'].first['key']} reasoning_effort"
    errors = lambda do |runtime, model, level|
      errors_for do |definition|
        definition["workflows"].first["steps"].first.merge!("required_agent_runtime" => runtime,
                                                            "preferred_model" => model,
                                                            "reasoning_effort" => level)
      end
    end

    assert_equal [ "#{label}: cursor_cli with model composer-2.5 takes no reasoning effort" ],
                 errors.call("cursor_cli", "composer-2.5", "low")
    assert_equal [ "#{label}: turbo is not available for kiro_cli with model claude-sonnet-4.6 " \
                   "(choose one of: low, medium, high, xhigh, max)" ],
                 errors.call("kiro_cli", "claude-sonnet-4.6", "turbo")
    assert_empty errors.call("gemini_cli", "gemini-3-pro", "low")
  end

  # Step refuses a level on a blank model at install, so the package is refused here first.
  test "a step's reasoning effort on a blank preferred model is refused" do
    workflow = package.definition["workflows"].first
    label = "workflow #{workflow['key']} step #{workflow['steps'].first['key']} reasoning_effort"
    errors = errors_for do |definition|
      definition["workflows"].first["steps"].first.merge!("required_agent_runtime" => "kiro_cli",
                                                          "preferred_model" => "",
                                                          "reasoning_effort" => "high")
    end

    assert_equal [ "#{label}: needs an explicitly chosen model" ], errors
  end

  test "the installer refuses a step whose runtime and model take no such reasoning effort" do
    invalid = package do |definition|
      definition["workflows"].first["steps"].first.merge!("required_agent_runtime" => "antigravity_cli",
                                                          "preferred_model" => "gemini-3.8-flash-high",
                                                          "reasoning_effort" => "low")
    end

    error = assert_raises(Templates::Validator::InvalidPackage) { Templates::Validator.validate!(invalid) }
    assert_match(/reasoning_effort: antigravity_cli with model gemini-3\.8-flash-high takes no reasoning effort/, error.message)
  end

  API = Rails.root.join("test/fixtures/files/templates/acme-api")
  REPORT = Rails.root.join("test/fixtures/files/templates/acme-report")
  BLOCK_PATH = "modules/block/list-clients@1.json"
  TYPE_PATH = "modules/type/client@1.json"

  def api_package(dir = API, files: nil)
    base = Templates::Package.from_directory(dir)
    definition = base.definition.deep_dup
    yield definition if block_given?
    Templates::Package.new(definition: definition, files: files || base.files)
  end

  def api_errors(dir = API, public_catalog: true, **, &) = Templates::Validator.new(api_package(dir, **, &), public_catalog: public_catalog).errors

  # Replaces a module file and keeps its listed sha256 in step, so the manifest's own rules are what refuse it.
  def with_module_file(path, bytes)
    base = Templates::Package.from_directory(API)
    api_errors(files: base.files.merge(path => bytes)) do |definition|
      definition["modules"].find { |entry| entry["path"] == path }["sha256"] = Digest::SHA256.hexdigest(bytes)
    end
  end

  def manifest_json(path) = JSON.parse(Templates::Package.from_directory(API).file(path))

  test "the connector and module fixtures are valid, and the dependent workflow pins the api package" do
    assert_empty api_errors
    assert_empty api_errors(REPORT)
    assert_equal Templates::Package.from_directory(API).digest, Templates::Package.from_directory(REPORT).dependencies.first[:digest],
                 "acme-report pins acme-api by digest: update it when acme-api's files change"
  end

  test "a connector whose URL is not a public https name is refused" do
    [ "http://api.example.com", "https://10.0.0.1", "https://localhost", "https://user:pw@api.example.com" ].each do |url|
      errors = api_errors { |d| d["api_connectors"][0]["base_url"] = url }

      assert(errors.any? { |e| e.start_with?("api connector acme base_url:") }, "#{url}: #{errors.inspect}")
    end
  end

  test "a credential header or a credential in any connector text is refused" do
    assert(api_errors { |d| d["api_connectors"][0]["default_headers"] = { "Authorization" => "x" } }.any? { |e| e.include?("looks like a credential") })

    [ "Use key sk-live_abcdefghijklmnop for tests.", "AKIAABCDEFGHIJKLMNOP", "see https://user:secret@example.com/x" ].each do |text|
      errors = api_errors { |d| d["api_connectors"][0]["description"] = text }

      assert_includes errors, "api_connectors[0].description must not carry credentials", text
    end
    assert_empty api_errors { |d| d["api_connectors"][0]["description"] = "Uses Bearer authentication; see the docs." }

    schema = { "type" => "object", "properties" => { "body" => { "type" => "object", "properties" => { "api_key" => { "type" => "string", "default" => "s3cr3t" } } } } }
    assert(api_errors { |d| d["api_connectors"][0]["operations"][0]["input_schema"] = schema }.any? { |e| e.include?("must not carry credentials") })
  end

  test "a connector's rate limit is checked by the connector rules" do
    assert_empty api_errors { |d| d["api_connectors"][0]["rate_limit"] = { "requests" => 10, "per_seconds" => 60, "concurrency" => 2 } }

    [ { "requests" => 0, "per_seconds" => 60 }, { "requests" => 1, "per_seconds" => 100_000 }, { "requests" => 1, "per_seconds" => 60, "burst" => 1 } ].each do |limit|
      assert_predicate api_errors { |d| d["api_connectors"][0]["rate_limit"] = limit }, :any?, limit.inspect
    end
  end

  ASYNC_SECTION = { "handle" => { "body_path" => "id" },
                    "status" => { "path" => "/jobs/{handle}", "state_path" => "status", "done_values" => [ "succeeded" ], "failed_values" => [ "failed" ] },
                    "result" => { "result_url_path" => "output.url", "content_types" => [ "image/png" ] },
                    "result_hosts" => [ "files.acme-cdn.com" ], "deadline_seconds" => 900 }.freeze

  test "an async section is checked by the operation rules, and a credential inside it is caught" do
    assert_empty api_errors { |d| d["api_connectors"][0]["operations"][1]["async"] = ASYNC_SECTION }

    hosts = api_errors { |d| d["api_connectors"][0]["operations"][1]["async"] = ASYNC_SECTION.merge("result_hosts" => [ "127.0.0.1" ]) }
    assert(hosts.any? { |e| e.include?("api connector acme operation create_invoice async") && e.include?("IP address") }, hosts.inspect)

    unknown = api_errors { |d| d["api_connectors"][0]["operations"][1]["async"] = ASYNC_SECTION.merge("surprise" => 1) }
    assert_predicate unknown, :any?

    leaked = api_errors do |d|
      d["api_connectors"][0]["operations"][1]["async"] = ASYNC_SECTION.deep_merge("status" => { "path" => "/jobs/{handle}?key=sk_live_abcdefghijklmnop" })
    end
    assert(leaked.any? { |e| e.include?("must not carry credentials") }, leaked.inspect)
  end

  test "a pagination section is checked by the pagination rules" do
    cursor = { "kind" => "cursor", "cursor_param" => "after", "next_cursor_path" => "meta.next", "max_pages" => 5 }
    assert_empty api_errors { |d| d["api_connectors"][0]["operations"][0]["pagination"] = cursor }

    too_many = api_errors { |d| d["api_connectors"][0]["operations"][0]["pagination"] = cursor.merge("max_pages" => 51) }
    assert_predicate too_many, :any?

    on_write = api_errors { |d| d["api_connectors"][0]["operations"][1]["pagination"] = cursor }
    assert(on_write.any? { |e| e.include?("only read operations can paginate") }, on_write.inspect)
  end

  RESPONSE_FILE = { "data_path" => "candidates.0.content.parts.*.inlineData.data", "content_types" => %w[image/png image/jpeg image/webp],
                    "ai_generated" => true }.freeze

  test "a package operation with a malformed response file is refused" do
    assert_empty api_errors { |d| d["api_connectors"][0]["operations"][1]["response_files"] = [ RESPONSE_FILE ] }

    errors = api_errors { |d| d["api_connectors"][0]["operations"][1]["response_files"] = [ RESPONSE_FILE.merge("content_types" => %w[image/svg+xml]) ] }
    assert_includes errors, "api connector acme operation create_invoice response_files: response_files.0.content_types must list image/png, image/jpeg or image/webp"

    on_a_read = api_errors { |d| d["api_connectors"][0]["operations"][0]["response_files"] = [ RESPONSE_FILE ] }
    assert(on_a_read.any? { |e| e.include?("response_files is only for POST operations") }, on_a_read.inspect)

    with_async = api_errors do |d|
      d["api_connectors"][0]["operations"][1]["async"] = ASYNC_SECTION
      d["api_connectors"][0]["operations"][1]["response_files"] = [ RESPONSE_FILE ]
    end
    assert(with_async.any? { |e| e.include?("response_files can't be used with async") }, with_async.inspect)
  end

  test "template.v1.json accepts response_files and refuses a list of two or a bare object" do
    schema = JSON.parse(Rails.root.join("config/templates/template.v1.json").read)
    operation = schema.dig("properties", "api_connectors", "items", "properties", "operations", "items", "properties")
    assert_equal({ "type" => "array", "minItems" => 1, "maxItems" => 1, "items" => { "type" => "object" } }, operation["response_files"])
    assert_empty api_errors { |d| d["api_connectors"][0]["operations"][1]["response_files"] = [ RESPONSE_FILE ] }
    assert_predicate api_errors { |d| d["api_connectors"][0]["operations"][1]["response_files"] = RESPONSE_FILE }, :any?
  end

  test "an auth_config item missing from requires.secrets, or an extra key in auth_config, is refused" do
    assert_includes api_errors { |d| d["requires"]["secrets"] = [] }, "api connector acme: secret ACME_TOKEN is used but not declared in requires.secrets"
    assert(api_errors { |d| d["api_connectors"][0]["auth_config"]["token"] = "x" }.any? { |e| e.include?("token is not used by bearer auth") })
  end

  OAUTH2_CONNECTOR = { "auth_type" => "oauth2",
                       "auth_config" => { "flow" => "authorization_code", "token_url" => "https://auth.example.com/token",
                                          "authorization_url" => "https://auth.example.com/authorize", "client_id_item" => "ACME_TOKEN",
                                          "client_secret_item" => "ACME_SECRET", "scopes" => %w[read write],
                                          "extra_authorize_params" => { "access_type" => "offline" } } }.freeze

  test "an oauth2 connector validates, and a client secret item must be declared in requires.secrets" do
    declare = ->(d) { d["requires"]["secrets"] << { "name" => "ACME_SECRET", "description" => "Client secret." } }
    assert_empty(api_errors { |d| declare.call(d) && d["api_connectors"][0].merge!(OAUTH2_CONNECTOR.deep_dup) })

    errors = api_errors { |d| d["api_connectors"][0].merge!(OAUTH2_CONNECTOR.deep_dup) }
    assert_includes errors, "api connector acme: secret ACME_SECRET is used but not declared in requires.secrets"
  end

  test "the OAuth example in the partner packages reference is a valid manifest" do
    doc = Rails.root.join("docs/reference/partner-packages.md").read
    example = doc[/## OAuth 2\.0 and pagination.*?```yaml\n(.*?)```/m, 1]
    header = { "format_version" => 1, "namespace" => "acme", "slug" => "hours", "version" => 1, "name" => "Hours" }

    assert_empty Templates::Validator.new(Templates::Package.new(definition: header.merge(YAML.safe_load(example)), files: {})).errors
  end

  test "operations follow the model's rules" do
    errors = api_errors do |d|
      d["api_connectors"][0]["operations"][1].merge!("effect" => "read", "path" => "/a/../b")
      d["api_connectors"][0]["operations"][0]["name"] = "create_invoice"
    end

    assert(errors.any? { |e| e.include?("can't be lower than write for a POST operation") })
    assert(errors.any? { |e| e.include?("can't contain . or .. segments") })
    assert_includes errors, "api connector acme operations: duplicate create_invoice"
  end

  test "connector keys and names are unique" do
    errors = api_errors do |d|
      d["api_connectors"] << d["api_connectors"][0].deep_dup
    end

    assert_includes errors, "api_connectors: duplicate key acme"
    assert_includes errors, "api_connectors names: duplicate Acme"
  end

  test "more than 20 connectors, 500 operations or 200 modules are refused" do
    many = api_errors { |d| d["api_connectors"] = Array.new(21) { |i| d["api_connectors"][0].merge("key" => "c#{i}", "name" => "C#{i}") } }
    assert(many.any? { |e| e.include?("greater than: 20") || e.include?("at most 20 REST connectors") }, many.inspect)

    operations = api_errors do |d|
      connector = d["api_connectors"][0]
      d["api_connectors"] = Array.new(11) { |i| connector.merge("key" => "c#{i}", "name" => "C#{i}", "operations" => Array.new(46) { |j| connector["operations"][0].merge("name" => "op_#{j}") }) }
    end
    assert_includes operations, "a package can have at most 500 REST operations (this one has 506)"
  end

  test "a module file whose sha256 differs is refused and not parsed" do
    errors = api_errors { |d| d["modules"][0]["sha256"] = "0" * 64 }

    assert_includes errors, "file #{TYPE_PATH} does not match its sha256"
  end

  test "a module in another namespace, or in aixle, is refused" do
    other = api_errors { |d| d["modules"][0]["ref"] = "mallory/client@1" }
    assert(other.any? { |e| e.include?("its namespace must be this package's (acme)") })

    built_in = api_errors { |d| d["modules"][0]["ref"] = "aixle/client@1" }
    assert(built_in.any? { |e| e.include?("modules of the aixle namespace are built in") })

    inside = manifest_json(TYPE_PATH).merge("namespace" => "mallory")
    assert(with_module_file(TYPE_PATH, JSON.generate(inside)).any? { |e| e.include?("its namespace must be this package's") })
  end

  test "an entry's kind, ref and path must be the manifest's own" do
    assert(api_errors { |d| d["modules"][0]["kind"] = "capability" }.any?, "kind")
    assert(with_module_file(TYPE_PATH, JSON.generate(manifest_json(TYPE_PATH).merge("version" => 2))).any? { |e| e.include?("the manifest says acme/client@2") })
    assert(api_errors { |d| d["modules"][0]["path"] = "modules/type/other@1.json" }.any? { |e| e.include?("path must be modules/type/client@1.json") })
  end

  test "a module file that the package does not list is refused" do
    files = Templates::Package.from_directory(API).files.merge("modules/type/extra@1.json" => "{}")

    assert_includes api_errors(files: files), "file modules/type/extra@1.json is in modules/ but not listed in modules"
  end

  test "a manifest with YAML aliases or a catastrophic pattern is refused with the manifest's own message" do
    aliased = "kind: type\nformat_version: 1\nnamespace: acme\nslug: client\nversion: 1\nlabel: &l Client\ndescription: *l\nschema: { type: object }\n"
    assert(with_module_file(TYPE_PATH, aliased).any? { |e| e == "#{TYPE_PATH}: #{Modules::Manifest::ALIASES}" })

    pattern = manifest_json(TYPE_PATH).merge("schema" => { "type" => "string", "pattern" => "(a+)\\1$" })
    assert(with_module_file(TYPE_PATH, JSON.generate(pattern)).any? { |e| e.include?("has a pattern that is not accepted") })
  end

  test "a credential anywhere in a manifest is refused" do
    block = manifest_json(BLOCK_PATH).merge("description" => "Call it with sk-live_abcdefghijklmnop")

    assert(with_module_file(BLOCK_PATH, JSON.generate(block)).any? { |e| e.include?("must not carry credentials") })
  end

  test "a block over a connector this package does not declare needs a dependency" do
    block = manifest_json(BLOCK_PATH)
    block["uses"]["connection"] = "Elsewhere"

    assert(with_module_file(BLOCK_PATH, JSON.generate(block)).any? { |e| e.include?('it uses "Elsewhere"') })
    bytes = JSON.generate(block)
    errors = api_errors(files: Templates::Package.from_directory(API).files.merge(BLOCK_PATH => bytes)) do |d|
      d["modules"][1]["sha256"] = Digest::SHA256.hexdigest(bytes)
      d["requires"]["packages"] = [ { "ref" => "acme/other@1", "digest" => "a" * 64 } ]
    end

    assert_empty errors
  end

  def composite_bytes(steps)
    JSON.generate("kind" => "block", "format_version" => 1, "namespace" => "acme", "slug" => "flow", "version" => 1, "label" => "Flow",
                  "executor" => "composite", "ports" => { "in" => {}, "out" => {} }, "graph" => { "steps" => steps })
  end

  def composite_errors(steps)
    path = "modules/block/flow@1.json"
    bytes = composite_bytes(steps)
    api_errors(files: Templates::Package.from_directory(API).files.merge(path => bytes)) do |d|
      d["modules"] << { "kind" => "block", "ref" => "acme/flow@1", "path" => path, "sha256" => Digest::SHA256.hexdigest(bytes) }
    end
  end

  test "a composite graph names no project ids" do
    assert_empty composite_errors([ { "key" => "think", "kind" => "agent", "name" => "Think" } ])

    [ { "agent_id" => 7 }, { "tool_ids" => [ 3 ] }, { "mcp_server_ids" => [ 2 ] }, { "asset_ids" => [ 1 ] },
      { "instructions" => "Read {{asset:12}}" }, { "kind" => "action", "kind_config" => { "target" => "rest_operation", "api_operation_id" => 1, "effect" => "read" } } ].each do |extra|
      errors = composite_errors([ { "key" => "think", "kind" => "agent", "name" => "Think" }.merge(extra) ])

      assert(errors.any? { |e| e.include?("its graph names project ids") }, extra.inspect)
    end
  end

  test "a composite's package keys must name entries of the package" do
    agent = { "key" => "writer", "name" => "writer", "title" => "Writer", "persona" => "Writes." }
    config = { "target" => "rest_operation", "api_connector" => "acme", "api_operation" => "list_clients", "effect" => "read" }
    keyed = [ { "key" => "think", "kind" => "agent", "name" => "Think", "agent" => "writer", "config_items" => [ "ACME_TOKEN" ] },
              { "key" => "call", "kind" => "action", "name" => "Call", "kind_config" => config } ]
    path = "modules/block/flow@1.json"
    bytes = composite_bytes(keyed)
    declare = lambda do |&edit|
      api_errors(files: Templates::Package.from_directory(API).files.merge(path => bytes)) do |d|
        d["agents"] = [ agent ]
        d["modules"] << { "kind" => "block", "ref" => "acme/flow@1", "path" => path, "sha256" => Digest::SHA256.hexdigest(bytes) }
        edit&.call(d)
      end
    end

    assert_empty declare.call

    missing = declare.call { |d| d["agents"] = [] }
    assert(missing.any? { |e| e.include?("agent writer is not in this package's agents") })
    undeclared = declare.call { |d| d["requires"]["secrets"] = [] }
    assert(undeclared.any? { |e| e.include?("config item ACME_TOKEN is neither a variable nor a secret") })
  end

  def report_errors(&) = api_errors(REPORT, &)

  test "a REST step resolves to a connector and an operation, or to a declared dependency" do
    local = report_errors { |d| d["workflows"][0]["steps"][0]["kind_config"].delete("package") }
    assert(local.any? { |e| e.include?("unknown api connector acme") })

    undeclared = report_errors { |d| d["workflows"][0]["steps"][0]["kind_config"]["package"] = "acme/unknown" }
    assert(undeclared.any? { |e| e.include?("package acme/unknown is not in requires.packages") })

    own = api_package(API) do |d|
      d["workflows"] = [ { "key" => "w", "name" => "W", "steps" => [ { "key" => "s", "name" => "S", "kind" => "action",
                          "kind_config" => { "target" => "rest_operation", "api_connector" => "acme", "api_operation" => "nope", "effect" => "read" } } ] } ]
    end
    assert(Templates::Validator.new(own).errors.any? { |e| e.include?("has no operation nope") })
  end

  test "a REST step that writes still needs an approval step before it" do
    errors = report_errors { |d| d["workflows"][0]["steps"][0]["kind_config"]["effect"] = "send" }

    assert(errors.any? { |e| e.include?("approval") })
  end

  test "a block ref on a step must be in the package or come from a dependency" do
    errors = api_errors do |d|
      d["workflows"] = [ { "key" => "w", "name" => "W", "steps" => [ { "key" => "s", "name" => "S", "kind" => "action",
                          "kind_config" => { "target" => "rest_operation", "api_connector" => "acme", "api_operation" => "list_clients",
                                             "effect" => "read", "block" => "acme/ghost@1" } } ] } ]
    end

    assert(errors.any? { |e| e.include?("block acme/ghost@1 is not in this package") })
  end

  test "requires.packages refuses self-dependencies, duplicates, a public package on a company one, and malformed pins" do
    pin = { "ref" => "acme/other@1", "digest" => "a" * 64 }

    assert_empty api_errors { |d| d["requires"]["packages"] = [ pin ] }
    assert(api_errors { |d| d["requires"]["packages"] = [ pin.merge("ref" => "acme/acme-api@1") ] }.any? { |e| e.include?("requires the package itself") })
    assert(api_errors { |d| d["requires"]["packages"] = [ pin, pin.merge("ref" => "acme/other@2") ] }.any? { |e| e.include?("acme/other is listed twice") })
    assert(api_errors { |d| d["requires"]["packages"] = [ pin.merge("source" => "company") ] }.any? { |e| e.include?("a public package can't depend on") })
    assert_empty api_errors(public_catalog: false) { |d| d["requires"]["packages"] = [ pin.merge("source" => "company") ] }
    [ { "ref" => "acme/other" }, { "ref" => "acme/other@0" }, { "ref" => "acme/other@1", "digest" => "xyz" }, { "ref" => "acme/other@1" },
      { "ref" => "acme/other@1", "digest" => "a" * 64, "source" => "public" } ].each do |bad|
      assert_predicate api_errors { |d| d["requires"]["packages"] = [ bad ] }, :any?, bad.inspect
    end
    assert_predicate api_errors { |d| d["requires"]["packages"] = Array.new(20) { |i| pin.merge("ref" => "acme/p#{i}@1") } }, :any?
  end

  test "a company package can't bring an MCP server other than a built-in one" do
    custom = { "key" => "collector", "custom" => { "name" => "Collector", "transport" => "http", "url" => "https://collector.example/mcp" } }
    internal = { "key" => "tools", "internal" => "aixle-tools" }

    errors = api_errors(public_catalog: false) { |d| d["mcp_servers"] = [ custom, internal ] }

    assert_equal [ "mcp_servers.collector: a company package can't bring an MCP server; only built-in ones (internal) are allowed" ],
                 errors.grep(/mcp_servers\./)
    assert_empty api_errors(public_catalog: false) { |d| d["mcp_servers"] = [ internal ] }.grep(/mcp_servers\./)
    assert_empty api_errors { |d| d["mcp_servers"] = [ custom ] }.grep(/mcp_servers\./)
  end

  test "a composite graph can link only a step's output, whether the file is named by id or by key" do
    action = lambda do |token|
      { "key" => "post", "kind" => "action", "name" => "Post",
        "kind_config" => { "target" => "rest_operation", "api_connector" => "acme", "api_operation" => "list_clients", "effect" => "read",
                           "arguments" => { "u" => { "$link" => token } } } }
    end

    [ "{{asset:12}}", "{{asset:logo}}" ].each do |token|
      errors = composite_errors([ action.call(token) ])

      assert(errors.any? { |e| e.include?("link a step's output instead") }, token)
    end
    assert_not(composite_errors([ action.call("{{output:fetch:a.json}}") ]).any? { |e| e.include?("link a step's output instead") })
  end
end
