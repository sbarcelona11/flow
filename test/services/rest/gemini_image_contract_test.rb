# frozen_string_literal: true

require "test_helper"

module Rest
  class GeminiImageContractTest < ActiveSupport::TestCase
    include CompositeHelper

    PACKAGE = Rails.root.join("catalog/templates/aixle-connectors/google-gemini-image")
    URL = "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-image:generateContent"
    KEY = "g-key-1"
    PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    ARGS = { "path" => { "model" => "gemini-2.5-flash-image" },
             "body" => { "contents" => [ { "parts" => [ { "text" => "a red kite over a beach" } ] } ],
                         "generationConfig" => { "responseModalities" => %w[IMAGE TEXT], "imageConfig" => { "aspectRatio" => "16:9" } } } }.freeze

    setup do
      @user = create(:user, :employee, :onboarding_completed)
      @company = @user.companies.first
      @project = create(:project, company: @company, owner: @user)
      enable_company_feature(:workflow_action_steps, @company)
      resolve_hosts_publicly!
      version = record_version(Templates::Package.from_directory(PACKAGE))
      Templates::Installer.new(package_version: version, user: @user, target: { project: @project }, idempotency_key: "gemini-contract",
                               secrets: { "GEMINI_API_KEY" => KEY }).apply
      @connector = ApiConnector.for_project(@project).find_by!(name: "Gemini")
      @operation = @connector.api_operations.find_by!(name: "generate_image")
      @block = ModuleDefinition.for_project(@project).find_by!(kind: "block")
      [ @connector, @operation, @block ].each { |row| row.update_columns(reviewed_at: Time.current, enabled: true) }
    end

    def answer(body, status: 200)
      stub_request(:post, URL).with(headers: { "x-goog-api-key" => KEY })
                              .to_return(status: status, body: body, headers: { "Content-Type" => "application/json; charset=UTF-8" })
    end

    def call = OperationCaller.call(operation: @operation, arguments: ARGS, project: @project)

    def image_answer(data: PNG, mime: "image/png")
      { candidates: [ { content: { parts: [ { text: "ok" }, { inlineData: { mimeType: mime, data: data } } ] }, finishReason: "STOP" } ] }.to_json
    end

    test "the shipped operation decodes Google's answer and sends the key only in the header" do
      stub = answer(file_fixture("gemini/image.json").read)
      result = call
      assert_requested stub
      assert_equal [ true, "image/png", "gemini-2.5-flash-image" ], [ result.ok?, result.file.content_type, result.file.provenance["model"] ]
      assert_equal [ true, 70 ], [ result.file.provenance["ai_generated"], result.file.bytes ]
      assert_not_includes result.structured.to_json, KEY
      assert_not_includes result.structured.to_json, PNG[0, 40]
      result.file.io.close!
    end

    test "the request body carries the prompt and options as given and the model only in the path" do
      stub = answer(file_fixture("gemini/image.json").read)
      stub.with(body: { "contents" => [ { "parts" => [ { "text" => "a red kite over a beach" } ] } ],
                        "generationConfig" => { "responseModalities" => %w[IMAGE TEXT], "imageConfig" => { "aspectRatio" => "16:9" } } })
      call.file.io.close!
      assert_requested stub
    end

    test "the decoded image file holds the bytes Google sent" do
      answer(file_fixture("gemini/image.json").read)
      result = call
      assert_equal Base64.strict_decode64(PNG), result.file.io.read
      result.file.io.close!
    end

    test "a text-only answer fails with the text as the reason" do
      answer(file_fixture("gemini/text_only.json").read)
      result = call
      assert_equal [ false, true, nil, "Gemini answered without an image: I can't draw that." ], [ result.ok?, result.charged, result.file, result.error ]
    end

    test "a blocked prompt fails with Google's block reason" do
      answer(file_fixture("gemini/blocked.json").read)
      result = call
      assert_equal [ false, true, nil, "Gemini answered without an image: SAFETY" ], [ result.ok?, result.charged, result.file, result.error ]
    end

    test "two images keep the first and drop the second" do
      answer(file_fixture("gemini/two_images.json").read)
      result = call
      assert_equal %w[kept dropped], result.structured.dig("candidates", 0, "content", "parts").filter_map { |part| part.dig("inlineData", "data", "file") }
      result.file.io.close!
    end

    test "a hostile answer stores nothing and does not echo the payload" do
      answer(image_answer(data: Base64.strict_encode64("GIF89a<html><script>alert(1)</script>")))
      result = call
      assert_equal [ false, true, nil, nil ], [ result.ok?, result.charged, result.file, result.structured ]
      assert_equal "Gemini sent a file that looks like image/gif, not PNG, JPEG or WebP", result.error
      answer(image_answer(data: "%%%#{PNG}"))
      assert_equal "Gemini sent an image that is not valid base64", call.error
    end

    test "a 400 for an unknown model is not charged and carries Google's message" do
      answer({ error: { code: 400, message: "models/gemini-9 is not found" } }.to_json, status: 400)
      result = call
      assert_equal [ false, false ], [ result.ok?, result.charged ]
      assert_includes result.error, "models/gemini-9 is not found"
      assert_not_includes result.error, KEY
    end

    test "the package installs as declared: operation, billing note, header auth, rate limit and a file block" do
      assert_equal [ "api_key_header", { "config_item_name" => "GEMINI_API_KEY", "header_name" => "x-goog-api-key" }, { "requests" => 10, "per_seconds" => 60 } ],
                   [ @connector.auth_type, @connector.auth_config, @connector.rate_limit.slice("requests", "per_seconds") ]
      assert_equal [ "write", 4, "POST" ], [ @operation.effect, @operation.cost_cents, @operation.http_method ]
      assert_equal %w[image/png image/jpeg image/webp], Packages::ResponseFileRules.summary(@operation.response_files).fetch(:content_types)
      assert @operation.response_files.first["ai_generated"]
      assert_includes ConfigItem.find_by!(scope: @project, name: "GEMINI_API_KEY").description, "billing-enabled"
    end

    test "the model setting says the id is deprecated and the first-call help is in the descriptions" do
      assert_equal @operation.input_schema, @block.manifest["config"]
      [ @operation.input_schema, @block.manifest["config"] ].each do |schema|
        model = schema.dig("properties", "path", "properties", "model", "description")
        assert_includes model, "deprecated by Google, shuts down 2027-03-15"
        assert_includes model, "aistudio.google.com/docs"
      end
      assert_includes @block.manifest["description"], "If the first call fails"
      assert_includes @operation.description, "If the first call fails"
      assert_includes @operation.description, "holds only for gemini-2.5-flash-image"
    end

    test "settings that would always fail after being billed are refused before sending" do
      with_modalities = ->(value) { ARGS.deep_merge("body" => { "generationConfig" => { "responseModalities" => value } }) }
      [ @operation.input_schema, @block.manifest["config"] ].each do |input_schema|
        schema = JSONSchemer.schema(input_schema)
        assert schema.valid?(with_modalities.call(%w[IMAGE TEXT]))
        assert_not schema.valid?(with_modalities.call(%w[TEXT]))
        assert_not schema.valid?(with_modalities.call(%w[IMAGE IMAGE]))
      end
    end

    test "the block is a Media node with an image file out port and a write effect" do
      node = Nodes::Contract.for_project(@project).find { |n| n.id == "block:aixle-connectors/gemini-generate-image@1" }
      assert_equal [ "Media", { "image" => "aixle/file@1" }, "write", {} ], [ node.category, node.out_ports, node.effect, node.in_ports ]
    end

    test "a step made from the block saves image.png" do
      workflow = create(:workflow, scope: @project, name: "Pictures")
      step = Modules::BlockInsertion.call(project: @project, workflow: workflow, ref: "aixle-connectors/gemini-generate-image@1", stored: true,
                                          bindings: { "path" => { "model" => "gemini-2.5-flash-image" }, "body" => ARGS["body"] }).steps.first
      assert_equal [ "image.png" ], step.output_asset_specs.map { |spec| spec["name"] }
    end
  end
end
