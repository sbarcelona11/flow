# frozen_string_literal: true

require "test_helper"

class Nodes::ContractTest < ActiveSupport::TestCase
  setup { @project = create(:project, :standalone) }

  def nodes = Nodes::Contract.for_project(@project)

  test "every node appears once with a known category and typed ports" do
    assert_equal nodes.map(&:id).uniq, nodes.map(&:id)
    nodes.each do |node|
      assert_includes Nodes::Contract::CATEGORIES, node.category, node.id
      (node.in_ports.values + node.out_ports.values).each { |type| assert Modules::Manifest.type_ref?(type), "#{node.id}: #{type}" }
      assert_kind_of Hash, node.settings
    end
  end

  test "the kinds, the data targets and every built-in block are described" do
    ids = nodes.map(&:id)
    Step::KINDS.each { |kind| assert_includes ids, "step:#{kind}" }
    Nodes::Contract::DATA_TARGETS.each { |target| assert_includes ids, "action:#{target}" }
    Modules::BuiltinBlocks.all.each { |manifest| assert_includes ids, "block:#{manifest.key}" }
    assert_equal %w[read read], nodes.select { |n| n.category == "Data" }.map(&:effect)
  end

  test "the Logic category lists Condition" do
    assert_equal %w[Start AI Apps Data Logic], Nodes::Contract::CATEGORIES.first(5)
    node = nodes.find { |candidate| candidate.id == "action:condition" }

    assert_equal [ "Condition", "Logic", "read", { "result" => Modules::PortTypes::BOOLEAN } ], [ node.name, node.category, node.effect, node.out_ports ]
    assert_equal %w[step:run_workflow step:for_each action:condition], nodes.select { |n| n.category == "Logic" }.map(&:id)
    assert_equal 4096, node.settings.dig("properties", "expression", "maxLength")
  end

  test "Logic lists Run a workflow" do
    node = nodes.find { |candidate| candidate.id == "step:run_workflow" }

    assert_equal [ "Run a workflow", "Logic", nil, {} ], [ node.name, node.category, node.effect, node.out_ports ]
    assert_equal %w[workflow_id inputs collect budget_cents output_name], node.settings["properties"].keys
    assert_equal 20, node.settings.dig("properties", "collect", "maxItems")
    assert_not node.settings["properties"].key?("for_each")
  end

  test "Logic lists For each item with the loop's settings and limits" do
    node = nodes.find { |candidate| candidate.id == "step:for_each" }
    settings = node.settings.dig("properties", "for_each")

    assert_equal [ "For each item", "Logic", nil, { "items" => "list<aixle/record@1>" } ], [ node.name, node.category, node.effect, node.out_ports ]
    assert_equal %w[workflow_id inputs collect budget_cents output_name for_each], node.settings["properties"].keys
    assert_equal %w[items item_key max_items max_parallel on_item_failure], settings["properties"].keys
    assert_equal [ 1, 100, 25 ], settings["properties"]["max_items"].values_at("minimum", "maximum", "default")
    assert_equal [ 1, 10, 3 ], settings["properties"]["max_parallel"].values_at("minimum", "maximum", "default")
    assert_equal [ %w[continue fail_fast], 256, %w[items] ], [ settings.dig("properties", "on_item_failure", "enum"), settings.dig("properties", "item_key", "maxLength"), settings["required"] ]
  end

  test "categories come from the table, then the effect, then Apps" do
    assert_equal "Review", Nodes::Contract.category_for_block("aixle/draft-review-approve@1", effect: nil)
    assert_equal "AI", Nodes::Contract.category_for_block("aixle/summarize-text@1", effect: nil)
    assert_equal "Delivery", Nodes::Contract.category_for_block("acme/post-message@1", effect: "send")
    assert_equal "Media", Nodes::Contract.category_for_block("aixle-connectors/gemini-generate-image@1", effect: "write")
    assert_equal "Apps", Nodes::Contract.category_for_block("acme/read-sheet@2", effect: "read")
  end

  test "output types of the data targets" do
    assert_equal "aixle/record@1", Nodes::Contract.output_type({ "target" => "transform", "output_format" => "json" }, "result.json")
    assert_equal "aixle/string@1", Nodes::Contract.output_type({ "target" => "transform", "output_format" => "text" }, "summary.txt")
    assert_equal "aixle/file@1", Nodes::Contract.output_type({ "target" => "http_request" }, "response.json")
    assert_nil Nodes::Contract.output_type({ "target" => "mcp_tool" }, "result.json")
  end

  test "a built-in block takes its effect and category from the registry entry" do
    manifest = Modules::BuiltinBlocks.all.first
    operation = Struct.new(:base_effect).new("send")
    entry = Modules::Registry::Entry.new(kind: "block", key: manifest.key, manifest: manifest, builtin: true, status: "valid",
                                         reason: nil, operation: operation)
    Modules::Registry.stubs(:new).returns(stub(blocks: [ entry ]))

    node = nodes.find { |candidate| candidate.id == "block:#{manifest.key}" }

    assert_equal "send", node.effect
    assert_equal "builtin", node.origin
    assert_equal "AI", node.category
  end

  test "a project block carries its effect, ports and settings" do
    manifest = { "kind" => "block", "namespace" => "acme", "slug" => "post-message", "version" => 1, "label" => "Post message",
                 "executor" => "action", "uses" => { "transport" => "mcp", "connection" => "Chat", "operation" => "post" },
                 "ports" => { "in" => { "text" => "aixle/string@1" }, "out" => {} }, "effect" => "send",
                 "config" => { "type" => "object", "properties" => { "channel" => { "type" => "string" } } } }
    operation = Struct.new(:base_effect, :key).new("write", "post")
    parsed = Modules::Manifest.from_hash(manifest)
    entry = Modules::Registry::Entry.new(kind: "block", key: parsed.key, manifest: parsed, builtin: false, status: "valid",
                                         reason: nil, operation: operation)
    Modules::Registry.stubs(:new).returns(stub(blocks: [ entry ]))

    node = nodes.find { |candidate| candidate.id == "block:acme/post-message@1" }

    assert_equal [ "project", "send", "Delivery" ], [ node.origin, node.effect, node.category ]
    assert_equal({ "text" => "aixle/string@1" }, node.in_ports)
    assert_equal manifest["config"], node.settings
  end

  test "a REST block carries its connection and a built-in block none" do
    create(:api_connector, :bearer, scope: @project, name: "CRM")
    manifest = Modules::Manifest.from_hash("kind" => "block", "namespace" => "acme", "slug" => "crm-read", "version" => 1, "label" => "CRM read",
                                           "executor" => "action", "uses" => { "transport" => "rest", "connection" => "CRM", "operation" => "list" },
                                           "ports" => { "in" => {}, "out" => {} })
    entry = Modules::Registry::Entry.new(kind: "block", key: manifest.key, manifest: manifest, builtin: false, status: "valid",
                                         reason: nil, operation: Struct.new(:base_effect, :key).new("read", "list"))
    Modules::Registry.stubs(:new).returns(stub(blocks: [ entry ]))

    by_id = Nodes::Contract.for_project(@project, user: @project.owner).index_by(&:id)

    assert_equal [ "CRM", "needs_secret" ], by_id.fetch("block:acme/crm-read@1").connection.values_at(:connector_name, :state)
    assert_nil by_id.fetch("step:agent").connection
    assert_nil by_id.fetch("action:transform").connection
    Modules::BuiltinBlocks.all.each { |built_in| assert_nil by_id.fetch("block:#{built_in.key}").connection, built_in.key }
  end

  test "the settings schemas agree with what a save accepts" do
    approval = nodes.find { |n| n.id == "step:approval" }.settings["properties"]
    wait = nodes.find { |n| n.id == "step:wait" }.settings["properties"]

    assert_equal Step::APPROVAL_ON_TIMEOUT, approval["on_timeout"]["enum"]
    assert_equal [ Step::APPROVAL_TIMEOUT_SECONDS.min, Step::APPROVAL_TIMEOUT_SECONDS.max ],
                 approval["timeout_seconds"].values_at("minimum", "maximum")
    assert_equal [ Step::APPROVAL_MAX_REVISIONS.min, Step::APPROVAL_MAX_REVISIONS.max ], approval["max_revisions"].values_at("minimum", "maximum")
    assert_equal Step::APPROVAL_REVIEWERS_MAX, approval["reviewers"]["maxItems"]
    assert_equal [ Step::WAIT_DELAY_SECONDS.min, Step::WAIT_DELAY_SECONDS.max ], wait["delay_seconds"].values_at("minimum", "maximum")
    %w[action:transform action:http_request].each do |id|
      assert_equal({ "type" => "object" }, nodes.find { |n| n.id == id }.settings["properties"]["arguments"], id)
    end
  end

  test "a block installed from this company's package is listed as company" do
    id = installed_block("lookup", company: @project.company)

    assert_equal "company", node_for(id).origin
  end

  test "a block installed from the public catalog stays project" do
    id = installed_block("lookup", company: nil)

    assert_equal "project", node_for(id).origin
  end

  test "a block another company published is never company" do
    id = installed_block("lookup", company: create(:company))

    assert_equal "project", node_for(id).origin
  end

  test "a block the project wrote itself stays project" do
    create(:module_definition, :control_block, scope: @project, slug: "own")

    assert_equal "project", node_for("block:acme/own@1").origin
  end

  test "listing the origins runs one query for the installs" do
    installed_block("first", company: @project.company)
    one = queries_during { nodes }
    installed_block("second", company: @project.company)
    installed_block("third", company: @project.company)

    assert_equal one, queries_during { nodes }
    assert_equal 3, nodes.count { |node| node.origin == "company" }
  end

  test "Read a URL takes its url from the step's arguments, not from a port" do
    assert_empty nodes.find { |n| n.id == "action:http_request" }.in_ports
  end

  private

  def node_for(id) = nodes.find { |node| node.id == id } || flunk("#{id} is not listed")

  def installed_block(slug, company:)
    version = if company
                create(:package_version, :company, company: company, kind: "module")
    else
                create(:package_version, kind: "module")
    end
    install = TemplateInstall.create!(project: @project, package_version: version, namespace: version.namespace, slug: version.slug,
                                      version: version.version, package_digest: version.package_digest, idempotency_key: SecureRandom.uuid)
    create(:module_definition, :control_block, scope: @project, slug: slug, origin: "package", template_install: install)
    "block:acme/#{slug}@1"
  end

  def queries_during(&)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &)
    count
  end
end
