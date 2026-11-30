# frozen_string_literal: true

require "test_helper"

module Actions
  class BlockOutputNameTest < ActiveSupport::TestCase
    setup do
      @company = create(:company)
      @project = create(:project, company: @company, owner: create(:user, company: @company))
      @workflow = create(:workflow, scope: @project)
      @server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing", snapshot_tools: [
        { "name" => "search", "annotations" => { "readOnlyHint" => true } }
      ])
      manifest = { "kind" => "block", "namespace" => "acme", "slug" => "lookup", "version" => 1, "label" => "lookup",
                   "executor" => "action", "ports" => { "in" => {}, "out" => { "hits" => "aixle/string@1" } },
                   "uses" => { "transport" => "mcp", "connection" => "Billing", "operation" => "search" } }
      create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: "lookup", manifest: manifest)
    end

    def problems(**overrides)
      config = { "target" => "mcp_tool", "mcp_server_id" => @server.id, "tool" => "search", "effect" => "read",
                 "arguments" => {}, "block" => "acme/lookup@1" }.merge(overrides)
      with_feature(:workflow_action_steps, true, company: @company) do
        build(:step, workflow: @workflow, kind: "action", agent: nil, kind_config: config).tap(&:valid?).errors[:base]
      end
    end

    test "a block step's output is named after the block's first out port" do
      assert_empty problems("output_name" => "hits.json")
      assert_empty problems
    end

    test "any other name chosen for a block step is refused" do
      assert_equal [ "The output name must be hits.json for block acme/lookup@1." ], problems("output_name" => "found.json")
    end

    test "a file block accepts image.png and refuses image.json and result.json" do
      connector = create(:api_connector, scope: @project, name: "Gemini")
      operation = create(:api_operation, api_connector: connector, name: "generate_image", http_method: "POST", path: "/g", effect: "write",
                                         response_files: [ { "data_path" => "a.*.b", "content_types" => %w[image/png] } ])
      manifest = { "kind" => "block", "namespace" => "acme", "slug" => "make-image", "version" => 1, "label" => "make-image",
                   "executor" => "action", "ports" => { "in" => {}, "out" => { "image" => "aixle/file@1" } },
                   "uses" => { "transport" => "rest", "connection" => "Gemini", "operation" => "generate_image" } }
      create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: "make-image", manifest: manifest)
      rest = { "target" => "rest_operation", "api_operation_id" => operation.id, "block" => "acme/make-image@1", "effect" => "write", "arguments" => {} }

      block_message = [ "The output name must be image.png for block acme/make-image@1." ]
      image_message = "output_name must end in .png for an operation that returns an image"

      assert_empty problems(**rest, "output_name" => "image.png")
      assert_equal [ image_message ], problems(**rest, "output_name" => "image.json")
      assert_equal [ image_message ], problems(**rest, "output_name" => "result.json")
      assert_equal block_message, Actions::BlockCheck.errors(@project, rest.merge("output_name" => "image.json"))
      assert_equal block_message, Actions::BlockCheck.errors(@project, rest.merge("output_name" => "result.json"))
      assert_empty Actions::BlockCheck.errors(@project, rest.merge("output_name" => "image.png"))
    end

    test "a jpeg file block accepts image.jpg and image.jpeg, as the rules do, and says which names fit" do
      connector = create(:api_connector, scope: @project, name: "Cam")
      operation = create(:api_operation, api_connector: connector, name: "snap", http_method: "POST", path: "/s", effect: "write",
                                         response_files: [ { "data_path" => "a.*.b", "content_types" => %w[image/jpeg] } ])
      manifest = { "kind" => "block", "namespace" => "acme", "slug" => "snap", "version" => 1, "label" => "snap",
                   "executor" => "action", "ports" => { "in" => {}, "out" => { "photo" => "aixle/file@1" } },
                   "uses" => { "transport" => "rest", "connection" => "Cam", "operation" => "snap" } }
      create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: "snap", manifest: manifest)
      rest = { "target" => "rest_operation", "api_operation_id" => operation.id, "block" => "acme/snap@1", "effect" => "write", "arguments" => {} }

      assert_empty Actions::BlockCheck.errors(@project, rest.merge("output_name" => "photo.jpg"))
      assert_empty Actions::BlockCheck.errors(@project, rest.merge("output_name" => "photo.jpeg"))
      assert_equal [ "The output name must be photo.jpg or photo.jpeg for block acme/snap@1." ],
                   Actions::BlockCheck.errors(@project, rest.merge("output_name" => "photo.png"))
      assert_equal [ "The output name must be photo.jpg or photo.jpeg for block acme/snap@1." ],
                   Actions::BlockCheck.errors(@project, rest.merge("output_name" => "other.jpg"))
    end
  end
end
