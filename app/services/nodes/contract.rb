# frozen_string_literal: true

module Nodes
  # One description of every node the builder can place: the step kinds, the data targets and the blocks.
  module Contract
    Descriptor = Data.define(:id, :name, :category, :origin, :in_ports, :out_ports, :settings, :effect, :connection)

    CATEGORIES = %w[Start AI Apps Data Logic Review Delivery Media].freeze
    DATA_TARGETS = %w[transform http_request condition].freeze
    BLOCK_CATEGORY = {
      "aixle/draft-review-approve" => "Review",
      "aixle/wait-then-continue" => "Review",
      "aixle/*" => "AI",
      "aixle-connectors/gemini-generate-image" => "Media"
    }.freeze

    OBJECT = { "type" => "object", "additionalProperties" => false }.freeze

    RUN_WORKFLOW_PROPERTIES = {
      "workflow_id" => { "type" => "integer" },
      "inputs" => { "type" => "object" },
      "collect" => {
        "type" => "array", "maxItems" => Step::RUN_WORKFLOW_COLLECT_MAX,
        "items" => OBJECT.merge("properties" => { "step_key" => { "type" => "string" }, "output_name" => { "type" => "string" } },
                                "required" => %w[step_key output_name])
      },
      "budget_cents" => { "type" => "integer", "minimum" => 1, "maximum" => Budgets::MAX_CENTS },
      "output_name" => { "type" => "string" }
    }.freeze

    FOR_EACH_SETTINGS = OBJECT.merge(
      "properties" => {
        "items" => { "type" => "object" },
        "item_key" => { "type" => "string", "maxLength" => Workflows::ForEach::ITEM_KEY_MAX_BYTES },
        "max_items" => { "type" => "integer", "minimum" => 1, "maximum" => Step::FOR_EACH_MAX_ITEMS, "default" => Step::FOR_EACH_DEFAULT_ITEMS },
        "max_parallel" => { "type" => "integer", "minimum" => 1, "maximum" => Step::FOR_EACH_MAX_PARALLEL, "default" => Step::FOR_EACH_DEFAULT_PARALLEL },
        "on_item_failure" => { "type" => "string", "enum" => Workflows::ForEach::ON_ITEM_FAILURE, "default" => "continue" }
      },
      "required" => %w[items]
    ).freeze

    SETTINGS = {
      "step:agent" => OBJECT.merge("properties" => {}),
      "step:action" => OBJECT.merge("properties" => {}),
      "step:run_workflow" => OBJECT.merge("properties" => RUN_WORKFLOW_PROPERTIES),
      "step:for_each" => OBJECT.merge("properties" => RUN_WORKFLOW_PROPERTIES.merge("for_each" => FOR_EACH_SETTINGS), "required" => %w[for_each]),
      "step:wait" => OBJECT.merge("properties" => {
        "delay_seconds" => { "type" => "integer", "minimum" => Step::WAIT_DELAY_SECONDS.min, "maximum" => Step::WAIT_DELAY_SECONDS.max },
        "until_context_key" => { "type" => "string" }
      }),
      "step:approval" => OBJECT.merge("properties" => {
        "timeout_seconds" => { "type" => "integer", "minimum" => Step::APPROVAL_TIMEOUT_SECONDS.min, "maximum" => Step::APPROVAL_TIMEOUT_SECONDS.max },
        "on_timeout" => { "type" => "string", "enum" => Step::APPROVAL_ON_TIMEOUT },
        "allow_edit" => { "type" => "boolean" },
        "max_revisions" => { "type" => "integer", "minimum" => Step::APPROVAL_MAX_REVISIONS.min, "maximum" => Step::APPROVAL_MAX_REVISIONS.max },
        "reviewers" => {
          "type" => "array", "maxItems" => Step::APPROVAL_REVIEWERS_MAX,
          "items" => OBJECT.merge("properties" => { "type" => { "type" => "string", "enum" => %w[user team] }, "id" => { "type" => "integer" } },
                                  "required" => %w[type id])
        },
        "notify" => { "type" => "boolean" }
      }),
      "action:transform" => OBJECT.merge("properties" => {
        "expression" => { "type" => "string", "maxLength" => 4096 },
        "arguments" => { "type" => "object" },
        "output_format" => { "type" => "string", "enum" => %w[json text] },
        "output_name" => { "type" => "string" }
      }),
      "action:condition" => OBJECT.merge("properties" => {
        "expression" => { "type" => "string", "maxLength" => 4096 },
        "arguments" => { "type" => "object" },
        "output_name" => { "type" => "string" }
      }),
      "action:http_request" => OBJECT.merge("properties" => {
        "method" => { "const" => "GET" },
        "arguments" => { "type" => "object" },
        "secret_id" => { "type" => "integer" },
        "secret_header" => { "type" => "string" },
        "secret_prefix" => { "type" => "string" },
        "timeout_seconds" => { "type" => "integer", "minimum" => 1, "maximum" => 60 },
        "max_bytes" => { "type" => "integer", "minimum" => 1, "maximum" => 10_485_760 },
        "output_name" => { "type" => "string" }
      })
    }.freeze

    module_function

    def for_project(project, user: nil)
      nodes = kinds + targets
      entries = Modules::Registry.new(project).blocks
      effects = entries.to_h { |entry| [ entry.key, entry.effect ] }
      Modules::BuiltinBlocks.loadable.blocks.each do |manifest|
        nodes << block_node(manifest, origin: "builtin", effect: effects[manifest.key], project: project, user: user)
      end
      listed = nodes.map(&:id)
      from_company = company_block_keys(project)
      entries.each do |entry|
        next unless entry.status == "valid" && entry.manifest
        next if listed.include?("block:#{entry.key}")

        origin = from_company.include?(entry.key) ? "company" : "project"
        nodes << block_node(entry.manifest, origin: origin, effect: entry.effect, project: project, user: user)
      end
      nodes
    end

    def company_block_keys(project)
      ModuleDefinition.for_project(project).where(kind: "block").joins(template_install: :package_version)
                      .where(package_versions: { company_id: project.company_id })
                      .pluck("module_definitions.namespace", "module_definitions.slug", "module_definitions.version").to_set { |namespace, slug, version| "#{namespace}/#{slug}@#{version}" }
    end

    def category_for_block(key, effect:)
      namespace, slug, = Modules::Manifest.split_ref(key)
      BLOCK_CATEGORY["#{namespace}/#{slug}"] || BLOCK_CATEGORY["#{namespace}/*"] ||
        (%w[send irreversible].include?(effect) ? "Delivery" : "Apps")
    end

    def output_type(kind_config, file)
      case kind_config["target"]
      when "rest_operation" then Modules::PortTypes::FILE if Modules::BlockOutput.image_file?(file)
      when "transform" then kind_config["output_format"] == "text" ? Modules::PortTypes::STRING : Modules::PortTypes::RECORD
      when "http_request" then Modules::PortTypes::FILE
      end
    end

    def kinds
      [
        node("step:agent", "Agent step", "AI", out: { "output" => Modules::PortTypes::FILE }),
        node("step:approval", "Approval", "Review"),
        node("step:wait", "Wait", "Review"),
        node("step:action", "Action", "Apps"),
        node("step:run_workflow", "Run a workflow", "Logic"),
        node("step:for_each", "For each item", "Logic", out: { "items" => Workflows::CollectedOutput.list_type(Workflows::CollectedOutput::ITEMS_FILE) })
      ]
    end

    def targets
      [
        node("action:transform", "Transform data", "Data", out: { "result" => Modules::PortTypes::RECORD }, effect: "read"),
        node("action:http_request", "Read a URL", "Data", out: { "response" => Modules::PortTypes::FILE }, effect: "read"),
        node("action:condition", "Condition", "Logic", out: { "result" => Modules::PortTypes::BOOLEAN }, effect: "read")
      ]
    end

    def node(id, name, category, in_ports: {}, out: {}, effect: nil)
      Descriptor.new(id: id, name: name, category: category, origin: "core", in_ports: in_ports, out_ports: out,
                     settings: SETTINGS.fetch(id), effect: effect, connection: nil)
    end

    def block_node(manifest, origin:, effect:, project: nil, user: nil)
      ports = manifest.ports || {}
      Descriptor.new(id: "block:#{manifest.key}", name: manifest.label, category: category_for_block(manifest.key, effect: effect),
                     origin: origin, in_ports: port_types(ports["in"]), out_ports: port_types(ports["out"]),
                     settings: manifest.config || {}, effect: effect,
                     connection: project && Connection.for(project, manifest, user: user))
    end

    def port_types(side)
      (side || {}).filter_map do |name, port|
        type = port.is_a?(Hash) ? port["type"] : port
        [ name, type ] if type
      end.to_h
    end
  end
end
