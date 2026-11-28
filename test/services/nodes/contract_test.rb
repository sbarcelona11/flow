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

  test "categories come from the table, then the effect, then Apps" do
    assert_equal "Review", Nodes::Contract.category_for_block("aixle/draft-review-approve@1", effect: nil)
    assert_equal "AI", Nodes::Contract.category_for_block("aixle/summarize-text@1", effect: nil)
    assert_equal "Delivery", Nodes::Contract.category_for_block("acme/post-message@1", effect: "send")
    assert_equal "Apps", Nodes::Contract.category_for_block("acme/read-sheet@2", effect: "read")
  end

  test "output types of the data targets" do
    assert_equal "aixle/record@1", Nodes::Contract.output_type({ "target" => "transform", "output_format" => "json" }, "result.json")
    assert_equal "aixle/string@1", Nodes::Contract.output_type({ "target" => "transform", "output_format" => "text" }, "summary.txt")
    assert_equal "aixle/file@1", Nodes::Contract.output_type({ "target" => "http_request" }, "response.json")
    assert_nil Nodes::Contract.output_type({ "target" => "mcp_tool" }, "result.json")
  end
end
