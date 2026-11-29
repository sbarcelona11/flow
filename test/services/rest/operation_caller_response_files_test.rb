# frozen_string_literal: true

require "test_helper"

module Rest
  class OperationCallerResponseFilesTest < ActiveSupport::TestCase
    PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    PNG_HEAD = "\x89PNG\r\n\x1a\n".b
    GEMINI = { "data_path" => "candidates.0.content.parts.*.inlineData.data",
               "mime_path" => "candidates.0.content.parts.*.inlineData.mimeType",
               "content_types" => %w[image/png image/jpeg image/webp], "ai_generated" => true, "model_argument" => "path.model",
               "reason_paths" => %w[promptFeedback.blockReason candidates.0.finishReason] }.freeze
    ARGS = { "path" => { "model" => "gemini-2.5-flash-image" }, "body" => { "contents" => [ { "parts" => [ { "text" => "a cat" } ] } ] } }.freeze
    URL = "https://api.example.com/v1beta/models/gemini-2.5-flash-image:generateContent"
    SCHEMA = { "type" => "object", "properties" => { "path" => { "type" => "object", "properties" => { "model" => { "type" => "string" } }, "required" => [ "model" ] },
                                                     "body" => { "type" => "object" } } }.freeze

    setup do
      resolve_hosts_publicly!
      @project = create(:project, :standalone)
      @connector = create(:api_connector, scope: @project, name: "Gemini", base_url: "https://api.example.com")
      @operation = create_operation
      @tmpdir = Dir.mktmpdir("operation_caller_files_test")
      @original_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = @tmpdir
    end

    teardown do
      ENV["TMPDIR"] = @original_tmpdir
      FileUtils.remove_entry(@tmpdir)
    end

    def create_operation(name: "generate_image", response_files: [ GEMINI ])
      create(:api_operation, api_connector: @connector, name: name, http_method: "POST", path: "/v1beta/models/{model}:generateContent",
                             effect: "write", input_schema: SCHEMA, response_files: response_files)
    end

    def call(operation = @operation)
      OperationCaller.call(operation: operation, arguments: ARGS, project: @project)
    end

    def stub_gemini(body, status: 200, content_type: "application/json")
      stub_request(:post, URL).to_return(status: status, body: body, headers: { "Content-Type" => content_type })
    end

    def image_answer(data: PNG, mime: "image/png")
      { candidates: [ { content: { parts: [ { text: "ok" }, { inlineData: { mimeType: mime, data: data } } ] } } ] }.to_json
    end

    def capture_log
      io = StringIO.new
      original = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(io)
      yield
      io.string
    ensure
      Rails.logger = original
    end

    def leftover_files = Dir.children(@tmpdir)

    test "the image becomes a file with its provenance and the JSON keeps only placeholders" do
      stub_gemini(file_fixture("gemini/image.json").read)
      result = call
      assert result.ok?
      assert_equal [ "image/png", 70 ], [ result.file.content_type, result.file.bytes ]
      assert_equal({ "generated_by" => "Gemini / generate_image", "model" => "gemini-2.5-flash-image", "ai_generated" => true }, result.file.provenance)
      assert_equal({ "file" => "kept", "bytes" => 70 }, result.structured.dig("candidates", 0, "content", "parts", 1, "inlineData", "data"))
      assert_not_includes result.structured.to_json, PNG[0, 40]
      assert_equal [ false, 200 ], [ result.charged, result.status ]
      result.file.io.close!
    end

    test "two images keep the first and drop the rest" do
      stub_gemini(file_fixture("gemini/two_images.json").read)
      result = call
      parts = result.structured.dig("candidates", 0, "content", "parts")
      assert_equal %w[kept dropped], parts.filter_map { |p| p.dig("inlineData", "data", "file") }
      result.file.io.close!
    end

    test "an answer without an image is a charged failure with the provider's reason" do
      stub_gemini(file_fixture("gemini/blocked.json").read)
      result = call
      assert_equal [ false, true, false, "Gemini answered without an image: SAFETY" ], [ result.ok?, result.charged, result.unknown?, result.error ]
      stub_gemini(file_fixture("gemini/text_only.json").read)
      assert_equal "Gemini answered without an image: I can't draw that.", call.error
    end

    test "hostile payloads are refused before anything is kept" do
      {
        "not base64" => [ "image/png", "%%%not-base64%%%", "Gemini sent an image that is not valid base64" ],
        "truncated" => [ "image/png", PNG[0..-3], "Gemini sent an image that is not valid base64" ],
        "line breaks" => [ "image/png", PNG.scan(/.{1,20}/).join("\n"), "Gemini sent an image that is not valid base64" ],
        "svg as png" => [ "image/png", Base64.strict_encode64(%(<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>)), "Gemini sent a file that looks like image/svg+xml, not PNG, JPEG or WebP" ],
        "gif polyglot" => [ "image/png", Base64.strict_encode64("GIF89a<html><script>alert(1)</script>"), "Gemini sent a file that looks like image/gif, not PNG, JPEG or WebP" ],
        "declared svg" => [ "image/svg+xml", PNG, %(Gemini sent "image/svg+xml", not PNG, JPEG or WebP) ],
        "crlf mime" => [ "image/png\r\nX-Evil: 1", PNG, %(Gemini sent "image/png\\r\\nx-evil: 1", not PNG, JPEG or WebP) ]
      }.each do |label, (mime, data, message)|
        stub_gemini(image_answer(mime: mime, data: data))
        result = call
        assert_equal [ false, true, false, message ], [ result.ok?, result.charged, result.unknown?, result.error ], label
        assert_nil result.file, label
        assert_nil result.structured, label
      end
      assert_empty leftover_files
    end

    test "the read cap follows the declaration and never exceeds 40 MB" do
      small = create_operation(name: "small", response_files: [ GEMINI.merge("max_bytes" => 1_024) ])
      stub_gemini(image_answer(data: Base64.strict_encode64(PNG_HEAD + ("\0" * 2_000))))
      result = call(small)
      assert_equal [ false, true, false, "Gemini answered with more than 1 KB" ], [ result.ok?, result.charged, result.unknown?, result.error ]
      plain = create_operation(name: "plain", response_files: nil)
      stub_gemini("{\"a\":\"#{'x' * 11.megabytes}\"}")
      plain_result = call(plain)
      assert_equal [ true, false ], [ plain_result.unknown?, plain_result.charged ]
      assert_match(/more than 10 MB\z/, plain_result.error)
      bypassed = create_operation(name: "bypassed").tap { |op| op.update_columns(response_files: [ GEMINI.merge("max_bytes" => 100.megabytes) ]) }
      assert_equal 40.megabytes, OperationCaller.new(operation: bypassed, arguments: ARGS, project: @project).max_bytes
      assert_equal 20.megabytes, OperationCaller.new(operation: @operation, arguments: ARGS, project: @project).max_bytes
      assert_equal OperationCaller::MAX_BYTES, OperationCaller.new(operation: plain, arguments: ARGS, project: @project).max_bytes
    end

    test "a file operation without max_bytes stops at 20 MB" do
      stub_gemini("{\"a\":\"#{'x ' * 11.megabytes}\"}")
      result = call
      assert_equal [ false, true, "Gemini answered with more than 20 MB" ], [ result.ok?, result.charged, result.error ]
    end

    test "a file operation that stays under its cap is read in full above the plain 10 MB" do
      bytes = PNG_HEAD + Random.new(3).bytes(12.megabytes)
      stub_gemini(image_answer(data: Base64.strict_encode64(bytes)))
      result = call
      assert result.ok?
      assert_equal [ bytes.bytesize, Digest::SHA256.hexdigest(bytes) ], [ result.file.bytes, Digest::SHA256.hexdigest(result.file.io.read) ]
      assert_operator result.structured.to_json.bytesize, :<, 1_000
      result.file.io.close!
    end

    test "an oversized answer that is not a success keeps the existing rule" do
      small = create_operation(name: "small", response_files: [ GEMINI.merge("max_bytes" => 1_024) ])
      stub_gemini("x" * 5_000, status: 500, content_type: "text/plain")
      result = call(small)
      assert_equal [ false, true, false, "Gemini answered with more than 1 KB" ], [ result.ok?, result.unknown?, result.charged, result.error ]
    end

    test "an answer that is not JSON or is nested beyond the parser's limit is a charged failure" do
      stub_gemini("<html>#{PNG}</html>", content_type: "text/html")
      result = call
      assert_equal [ false, true, "Gemini did not answer POST /v1beta/models/{model}:generateContent with JSON" ], [ result.ok?, result.charged, result.error ]
      stub_gemini("#{'[' * 30}#{']' * 30}")
      assert_equal [ true, "Gemini did not answer POST /v1beta/models/{model}:generateContent with JSON" ], [ call.charged, call.error ]
      stub_gemini("")
      assert call.charged
    end

    test "a duplicate key is refused as not JSON, charged, with nothing printed" do
      body = %({"candidates":[{"content":{"parts":[{"inlineData":{"mimeType":"image/png","data":"#{PNG * 5}","data":"#{PNG}"}}]}}]})
      stub_gemini(body)
      result = nil
      _out, err = capture_io { result = call }
      assert_equal [ false, true, false, "Gemini did not answer POST /v1beta/models/{model}:generateContent with JSON" ],
                   [ result.ok?, result.charged, result.unknown?, result.error ]
      assert_nil result.file
      assert_nil result.structured
      assert_empty err
      assert_empty leftover_files
    end

    test "an answer the provider sent that Aixle Flow can't process is charged, not unknown, and keeps nothing" do
      stub_gemini(image_answer)
      Tempfile.stubs(:new).raises(Errno::ENOSPC)
      result = call
      assert_equal [ false, true, false, "Gemini sent an answer Aixle Flow could not read" ], [ result.ok?, result.charged, result.unknown?, result.error ]
      assert_nil result.file
      assert_nil result.structured
      assert_empty leftover_files
    end

    test "a lone surrogate is not JSON and invalid UTF-8 is scrubbed: both are charged or read, never unknown" do
      stub_gemini(%({"candidates":[{"content":{"parts":[{"text":"\\ud800"}]}}]}))
      lone = call
      assert_equal [ false, true, false ], [ lone.ok?, lone.charged, lone.unknown? ]
      stub_gemini(image_answer.sub('"ok"', %("bad \xFF")).b)
      scrubbed = call
      assert scrubbed.ok?, scrubbed.error
      scrubbed.file.io.close!
    end

    test "a row that bypassed validation is refused before anything is sent, and not charged" do
      async = { "handle" => { "body_path" => "id" } }
      {
        "async" => { async_config: async },
        "pagination" => { pagination_config: { "kind" => "link_header" } },
        "100 MB" => { response_files: [ GEMINI.merge("max_bytes" => 100.megabytes) ] },
        "svg" => { response_files: [ GEMINI.merge("content_types" => %w[image/svg+xml]) ] },
        "GET" => { http_method: "GET", effect: "read" }
      }.each do |label, columns|
        operation = create_operation(name: "bypassed_#{label.parameterize(separator: '_')}")
        operation.update_columns(columns)
        stub_gemini(image_answer)
        result = call(operation.reload)
        assert_equal [ false, false, false ], [ result.ok?, result.charged, result.unknown? ], label
        assert_match(/\AGemini bypassed_\w+ has an invalid image declaration \(.+\); nothing was sent\z/, result.error, label)
        assert_nil result.structured, label
        assert_nil result.file, label
      end
      assert_not_requested :any, /api\.example\.com/
    end

    test "a failed answer never repeats the image bytes in its error" do
      stub_gemini({ error: { message: "bad #{PNG * 30}", data: PNG }.to_json }.to_json, status: 400)
      result = call
      assert_equal [ false, false, false ], [ result.ok?, result.charged, result.unknown? ]
      assert_match(/\AGemini answered 400 to POST/, result.error)
      assert_not_includes result.error, PNG[0, 40]
      assert_includes result.error, "[data omitted]"
    end

    test "no trace of the image data in the log, the error, the structure or the headers" do
      body = image_answer
      logged = capture_log do
        stub_gemini(body)
        @ok = call
        stub_gemini(image_answer(data: "%%#{PNG}"))
        @refused = call
        stub_gemini(body, status: 500)
        @server = call
      end
      assert_not_includes logged, PNG[0, 30]
      [ @ok, @refused, @server ].each do |result|
        assert_not_includes [ result.error, result.structured.to_json, result.text, result.headers.to_json ].join, PNG[0, 30]
      end
      @ok.file.io.close!
    end

    test "a secret the provider echoes is redacted from the placeholders' structure, not from the image" do
      create(:config_item, scope: @project, name: "API_KEY", item_type: :secret, value: "k-secret-1")
      @connector.update!(auth_type: "api_key_query", auth_config: { "config_item_name" => "API_KEY", "query_param" => "key" })
      stub_request(:post, "#{URL}?key=k-secret-1").to_return(status: 200, headers: { "Content-Type" => "application/json" },
                                                              body: { note: "key k-secret-1", **JSON.parse(image_answer) }.to_json)
      result = call
      assert result.ok?
      assert_not_includes result.structured.to_json, "k-secret-1"
      assert_equal 70, result.file.bytes
      result.file.io.close!
    end
  end
end
