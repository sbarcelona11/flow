# frozen_string_literal: true

require "test_helper"

class DataFlow::CheckImageOutputsTest < ActiveSupport::TestCase
  include CompositeHelper

  GEMINI = { "data_path" => "candidates.0.content.parts.*.inlineData.data",
             "mime_path" => "candidates.0.content.parts.*.inlineData.mimeType",
             "content_types" => %w[image/png image/jpeg image/webp], "ai_generated" => true }.freeze
  SCHEMA = { "type" => "object", "properties" => { "body" => { "type" => "object" } } }.freeze
  USE_SCHEMA = { "type" => "object", "properties" => { "query" => { "type" => "object" } } }.freeze
  USE_CONFIG = { "type" => "object", "properties" => { "query" => { "x-type" => "aixle/string@1" } } }.freeze
  ARGS = { "body" => { "prompt" => "a cat" } }.freeze

  setup do
    build_composite_project
    @image_operation = create(:api_operation, api_connector: @connector, name: "generate_image", http_method: "POST",
                                              path: "/generate", effect: "write", input_schema: SCHEMA, response_files: [ GEMINI ])
    @text_operation = create(:api_operation, api_connector: @connector, name: "post_text", http_method: "POST", path: "/text",
                                             effect: "write", input_schema: USE_SCHEMA)
    stamp_composite(block_manifest("make-image", "generate_image", { "image" => "aixle/file@1" }))
    stamp_composite(block_manifest("make-image-string", "generate_image", { "image" => "aixle/string@1" }))
    stamp_composite(block_manifest("use-text", "post_text", { "done" => "aixle/string@1" }, USE_CONFIG))
    stamp_composite(consumer_manifest)
    stamp_composite(maker_composite)
    @image_step = insert("acme/make-image@1", ARGS)
  end

  def block_manifest(slug, operation, out, config = SCHEMA)
    { "kind" => "block", "namespace" => "acme", "slug" => slug, "version" => 1, "label" => slug, "executor" => "action",
      "uses" => { "transport" => "rest", "connection" => "billing", "operation" => operation },
      "ports" => { "in" => {}, "out" => out }, "config" => config }
  end

  def consumer_manifest
    { "kind" => "block", "namespace" => "local", "slug" => "consume-text", "version" => 1, "label" => "consume-text",
      "executor" => "composite", "ports" => { "in" => { "doc" => { "type" => "aixle/string@1" } }, "out" => {} },
      "graph" => { "steps" => [ { "key" => "work", "kind" => "agent", "name" => "Work", "instructions" => "Use {{port:doc}}",
                                  "depends_on" => [ "port:doc" ] } ] } }
  end

  def maker_composite
    inner = { "key" => "gen", "kind" => "action", "name" => "Gen",
              "kind_config" => { "target" => "rest_operation", "api_operation_id" => @image_operation.id, "effect" => "write",
                                 "arguments" => ARGS, "output_name" => "image.png" } }
    { "kind" => "block", "namespace" => "local", "slug" => "maker-flow", "version" => 1, "label" => "maker-flow", "executor" => "composite",
      "ports" => { "in" => {}, "out" => { "pic" => { "type" => "aixle/string@1", "step" => "gen", "output" => "image.png" } } },
      "graph" => { "steps" => [ inner ] } }
  end

  def insert(ref, bindings)
    Modules::BlockInsertion.call(project: @project, workflow: @workflow, ref: ref, bindings: bindings, stored: true).steps.first
  end

  def type_mismatches
    DataFlow::Check.for_workflow(@workflow.reload, project: @project).issues.select { |issue| issue.code == "type_mismatch" }
  end

  test "a block over a file operation outputs <port>.png" do
    assert_equal "image.png", @image_step.kind_config["output_name"]
    assert_equal [ "image.png" ], @image_step.output_asset_specs.map { |spec| spec["name"] }
  end

  test "an image output can't feed a text input" do
    verdict = Modules::PortTypes.check_binding("aixle/file@1", "aixle/string@1", file: "image.png")
    assert_equal "This output is a file that isn't text (.md, .txt or .json), so it can't feed a text input.", verdict.reason

    insert("acme/use-text@1", { "query" => "{{output:#{@image_step.id}:image.png}}" })
    assert_equal 1, type_mismatches.size
  end

  test "a text port bound to the image is refused on save with the port rule's reason" do
    insert("local/consume-text@1", { "doc" => { "output" => { "step" => @image_step.id, "file" => "image.png" } } })

    error = assert_raises(ActiveRecord::RecordInvalid) { Actions::OutputReferences.verify!(@workflow.reload) }
    assert_includes error.message, "This output is a file that isn't text (.md, .txt or .json), so it can't feed a text input."
  end

  test "the image stays a file when the block's manifest calls its port text" do
    step = insert("acme/make-image-string@1", ARGS)
    assert_equal "image.png", step.kind_config["output_name"]

    insert("acme/use-text@1", { "query" => "{{output:#{step.id}:image.png}}" })
    assert_equal 1, type_mismatches.size
  end

  test "a block over a plain operation still outputs <port>.json and feeds text" do
    step = insert("acme/use-text@1", { "query" => {} })
    assert_equal "done.json", step.kind_config["output_name"]

    insert("local/consume-text@1", { "doc" => { "output" => { "step" => step.id, "file" => "done.json" } } })
    assert_empty type_mismatches
    assert_nil Actions::OutputReferences.verify!(@workflow.reload)
  end

  test "a plain step over a file operation is typed as a file and can't feed a text port" do
    plain = create(:step, workflow: @workflow, name: "Plain", kind: "action", agent: nil, position: 9,
                          kind_config: { "target" => "rest_operation", "api_operation_id" => @image_operation.id, "effect" => "write",
                                         "arguments" => ARGS, "output_name" => "result.png" })
    insert("local/consume-text@1", { "doc" => { "output" => { "step" => plain.id, "file" => "result.png" } } })

    assert_equal 1, type_mismatches.size
  end

  test "a stored block step still named image.json is refused on its next save" do
    @image_step.kind_config = @image_step.kind_config.merge("output_name" => "image.json")

    assert_not @image_step.valid?
    assert_includes @image_step.errors[:base], "output_name must end in .png, .jpg, .jpeg, .webp for an operation that returns an image"
  end

  test "a composite's image out port is a file even when the author typed it as text" do
    gen = insert("local/maker-flow@1", {})
    insert("local/consume-text@1", { "doc" => { "output" => { "step" => gen.id, "file" => "image.png" } } })

    assert_equal 1, type_mismatches.size
  end

  test "a plain image step used as a whole text argument of a block is a type mismatch" do
    plain = create(:step, workflow: @workflow, name: "Plain", kind: "action", agent: nil, position: 9,
                          kind_config: { "target" => "rest_operation", "api_operation_id" => @image_operation.id, "effect" => "write",
                                         "arguments" => ARGS, "output_name" => "result.png" })
    insert("acme/use-text@1", { "query" => "{{output:#{plain.id}:result.png}}" })

    assert_equal 1, type_mismatches.size
  end

  test "a plain step over a plain operation keeps its old typing as a whole text argument" do
    plain = create(:step, workflow: @workflow, name: "Plain", kind: "action", agent: nil, position: 9,
                          kind_config: { "target" => "rest_operation", "api_operation_id" => @text_operation.id, "effect" => "write",
                                         "arguments" => { "query" => {} }, "output_name" => "result.json" })
    insert("acme/use-text@1", { "query" => "{{output:#{plain.id}:result.json}}" })

    assert_empty type_mismatches
  end

  test "a transform's record and a read URL's file keep their old typing as a whole text argument" do
    transform = create(:step, workflow: @workflow, name: "Shape", kind: "action", agent: nil, position: 8,
                              kind_config: { "target" => "transform", "expression" => "@", "arguments" => {}, "output_name" => "result.json" })
    insert("acme/use-text@1", { "query" => "{{output:#{transform.id}:result.json}}" })
    assert_empty type_mismatches

    read = create(:step, workflow: @workflow, name: "Read", kind: "action", agent: nil, position: 50,
                         kind_config: { "target" => "http_request", "method" => "GET", "arguments" => { "url" => "https://example.com/a" },
                                        "output_name" => "response.json" })
    insert("acme/use-text@1", { "query" => "{{output:#{read.id}:response.json}}" })
    assert_empty type_mismatches
  end

  test "a plain step must name an image" do
    config = { "target" => "rest_operation", "api_operation_id" => @image_operation.id, "effect" => "write", "arguments" => ARGS }
    assert_includes Actions::TargetCheck.errors(@project, config.merge("output_name" => "result.json")),
                    "output_name must end in .png, .jpg, .jpeg, .webp for an operation that returns an image"
    assert_empty Actions::TargetCheck.errors(@project, config.merge("output_name" => "result.png"))
    assert_equal "aixle/file@1", Nodes::Contract.output_type(config, "result.png")
  end
end
