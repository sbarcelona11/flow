# frozen_string_literal: true

require "test_helper"

class Actions::PortableTargetsTest < ActiveSupport::TestCase
  include CompositeHelper

  setup do
    build_composite_project
    @transform = create(:step, workflow: @workflow, name: "Shape", kind: "action", agent: nil,
                               kind_config: { "target" => "transform", "expression" => "@", "arguments" => {} })
  end

  test "the refusal names the target" do
    assert_equal "Transform data steps can't be put in a package or a block yet.", Actions::PortableTargets.refusal(@transform.kind_config)
    assert_equal "Read a URL steps can't be put in a package or a block yet.", Actions::PortableTargets.refusal("target" => "http_request")
    assert_nil Actions::PortableTargets.refusal("target" => "rest_operation")
  end

  test "packages and blocks refuse the data targets" do
    error = assert_raises(Templates::Exporter::ExportError) do
      Templates::Exporter.new(project: @project, namespace: "acme", slug: "exported", name: "Exported", include_board: false).call
    end
    assert_includes error.errors, "workflow Invoices step Shape: Transform data steps can't be put in a package or a block yet."

    extractor = Modules::Composite::Extractor
    invalid = assert_raises(extractor::Invalid) { extractor.new(workflow: @workflow, step_ids: [ @transform.id ], label: "Shapes").manifest }
    assert_equal "Shape: Transform data steps can't be put in a package or a block yet.", invalid.message
  end
end
