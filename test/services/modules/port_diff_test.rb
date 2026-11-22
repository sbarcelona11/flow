# frozen_string_literal: true

require "test_helper"

class Modules::PortDiffTest < ActiveSupport::TestCase
  def block(**overrides)
    base = { "kind" => "block", "format_version" => 1, "namespace" => "acme", "slug" => "hours", "version" => 1, "label" => "Hours",
             "executor" => "action", "effect" => "read",
             "ports" => { "in" => { "client" => "aixle/string@1" }, "out" => { "hours" => "aixle/number@1" } },
             "config" => { "type" => "object", "properties" => { "query" => { "type" => "object" }, "limit" => { "type" => "integer" } },
                           "required" => [ "query" ] },
             "uses" => { "transport" => "rest", "connection" => "Acme", "operation" => "list_hours" } }
    Modules::Manifest.from_hash(base.merge(overrides.transform_keys(&:to_s)))
  end

  def kinds(diff) = diff[:changes].map { |change| [ change[:kind], change[:name], change[:breaking] ] }

  test "the same manifest at a new version has no changes" do
    diff = Modules::PortDiff.between(block, block(version: 2))

    assert_equal({ changes: [], breaking: false }, diff)
  end

  test "ports added, removed and retyped are classified, removals and retypes breaking" do
    diff = Modules::PortDiff.between(block, block(version: 2, ports: { "in" => { "project" => "aixle/string@1" },
                                                                         "out" => { "hours" => "aixle/string@1", "total" => "aixle/number@1" } }))

    assert_equal [ [ "in_added", "project", false ], [ "in_removed", "client", true ], [ "out_added", "total", false ],
                   [ "out_retyped", "hours", true ] ], kinds(diff)
    assert diff[:breaking]
    retyped = diff[:changes].find { |change| change[:kind] == "out_retyped" }
    assert_equal [ "aixle/number@1", "aixle/string@1" ], [ retyped[:from], retyped[:to] ]
  end

  test "an input retyped is breaking" do
    diff = Modules::PortDiff.between(block, block(version: 2, ports: { "in" => { "client" => "aixle/number@1" }, "out" => { "hours" => "aixle/number@1" } }))

    assert_equal [ [ "in_retyped", "client", true ] ], kinds(diff)
  end

  test "settings added, removed and newly required, an optional addition the only compatible one" do
    config = { "type" => "object", "properties" => { "query" => { "type" => "object" }, "from" => { "type" => "string" },
                                                     "page" => { "type" => "integer" }, "to" => { "type" => "string" } },
               "required" => %w[query from to] }
    diff = Modules::PortDiff.between(block, block(version: 2, config: config))

    assert_equal [ [ "setting_added", "from", true ], [ "setting_added", "page", false ], [ "setting_added", "to", true ],
                   [ "setting_removed", "limit", true ] ], kinds(diff)

    now_required = { "type" => "object", "properties" => { "query" => { "type" => "object" }, "limit" => { "type" => "integer" } },
                     "required" => %w[query limit] }
    assert_equal [ [ "setting_now_required", "limit", true ] ], kinds(Modules::PortDiff.between(block, block(version: 2, config: now_required)))
  end

  test "a raised effect is breaking only when it needs an approval, a lowered one is no change" do
    assert_equal [ [ "effect_raised", nil, false ] ], kinds(Modules::PortDiff.between(block, block(version: 2, effect: "write")))
    assert_equal [ [ "effect_raised", nil, true ] ], kinds(Modules::PortDiff.between(block, block(version: 2, effect: "send")))
    assert_empty Modules::PortDiff.between(block(effect: "write"), block(version: 2))[:changes]
  end

  test "a different connection, operation or executor is breaking" do
    uses = { "transport" => "rest", "connection" => "Acme", "operation" => "list_all_hours" }
    diff = Modules::PortDiff.between(block, block(version: 2, uses: uses))

    assert_equal [ [ "uses_changed", nil, true ] ], kinds(diff)
    assert_equal [ "Acme / list_hours", "Acme / list_all_hours" ], diff[:changes].first.values_at(:from, :to)
    composite = Modules::Manifest.new(block.data.merge("version" => 2, "executor" => "composite"))
    assert_equal [ [ "executor_changed", nil, true ] ], kinds(Modules::PortDiff.between(block, composite))
  end
end
