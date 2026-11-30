# frozen_string_literal: true

require "test_helper"

class Actions::TargetCheckTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
  end

  def config(server, overrides = {})
    { "target" => "mcp_tool", "mcp_server_id" => server.id, "tool" => "search", "arguments" => {}, "effect" => "read" }.merge(overrides)
  end

  test "a step on a proposed server says it is waiting for review" do
    proposed = create(:mcp_server, :proposed, :with_tool_schemas, scope: @project, transport: :http)

    assert_equal [ "The action's server is waiting for review in Connectors, MCP servers." ],
                 Actions::TargetCheck.errors(@project, config(proposed))
  end

  test "a step on a server that was reviewed and then resubmitted says it is waiting for review" do
    server = create(:mcp_server, :with_tool_schemas, scope: @project, transport: :http)
    server.update!(url: "https://mcp.example.com/moved")

    assert_equal [ "The action's server is waiting for review in Connectors, MCP servers." ],
                 Actions::TargetCheck.errors(@project, config(server))
  end

  test "a server of another project keeps the generic message" do
    foreign = create(:mcp_server, :proposed, :with_tool_schemas, scope: create(:project, :standalone), transport: :http)

    assert_equal [ "The action's tool is not available in this project." ], Actions::TargetCheck.errors(@project, config(foreign))
  end

  test "a reviewed server's tool passes" do
    server = create(:mcp_server, :with_tool_schemas, scope: @project, transport: :http,
                                 snapshot_tools: [ { "name" => "search", "annotations" => { "readOnlyHint" => true } } ])

    assert_empty Actions::TargetCheck.errors(@project, config(server))
  end

  test "a plain step over an image operation must name an image file" do
    connector = create(:api_connector, scope: @project, name: "Gemini")
    operation = create(:api_operation, api_connector: connector, name: "generate_image", http_method: "POST", path: "/g", effect: "write",
                                       response_files: [ { "data_path" => "a.*.b", "content_types" => %w[image/png image/jpeg] } ])
    config = { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "write", "arguments" => {} }

    assert_equal [ "output_name must end in .png, .jpg, .jpeg for an operation that returns an image" ],
                 Actions::TargetCheck.errors(@project, config.merge("output_name" => "result.json"))
    assert_equal [ "output_name must end in .png, .jpg, .jpeg for an operation that returns an image" ],
                 Actions::TargetCheck.errors(@project, config.except("output_name"))
    assert_empty Actions::TargetCheck.errors(@project, config.merge("output_name" => "shot.JPG"))
  end

  test "a step over a plain operation keeps any output name" do
    operation = create(:api_operation, api_connector: create(:api_connector, scope: @project), http_method: "POST", path: "/p", effect: "write")
    config = { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "write", "arguments" => {} }

    assert_empty Actions::TargetCheck.errors(@project, config.merge("output_name" => "result.json"))
  end

  test "every image extension of a declared type is accepted on save, anything else is refused" do
    connector = create(:api_connector, scope: @project, name: "Gemini")
    operation = create(:api_operation, api_connector: connector, name: "generate_image", http_method: "POST", path: "/g", effect: "write",
                                       response_files: [ { "data_path" => "a.*.b", "content_types" => %w[image/png image/jpeg image/webp] } ])
    config = { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "write", "arguments" => {} }

    %w[photo.png photo.jpg photo.jpeg photo.webp PHOTO.JPEG].each do |name|
      assert_empty Actions::TargetCheck.errors(@project, config.merge("output_name" => name)), name
      assert_nil Actions::MediaAsset.image_name_error(name), name
    end
    %w[photo.gif photo.svg photo.json photo].each do |name|
      assert_not_empty Actions::TargetCheck.errors(@project, config.merge("output_name" => name)), name
      assert Actions::MediaAsset.image_name_error(name), name
    end
  end

  test "a jpeg-only operation accepts photo.jpeg and photo.jpg, not photo.png" do
    connector = create(:api_connector, scope: @project, name: "Cam")
    operation = create(:api_operation, api_connector: connector, name: "snap", http_method: "POST", path: "/s", effect: "write",
                                       response_files: [ { "data_path" => "a.*.b", "content_types" => %w[image/jpeg] } ])
    config = { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "write", "arguments" => {} }

    assert_empty Actions::TargetCheck.errors(@project, config.merge("output_name" => "photo.jpeg"))
    assert_empty Actions::TargetCheck.errors(@project, config.merge("output_name" => "photo.jpg"))
    assert_not_empty Actions::TargetCheck.errors(@project, config.merge("output_name" => "photo.png"))
  end
end
