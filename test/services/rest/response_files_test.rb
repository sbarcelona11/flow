# frozen_string_literal: true

require "test_helper"
require "benchmark"

module Rest
  class ResponseFilesTest < ActiveSupport::TestCase
    PNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    PNG_BYTES = Base64.strict_decode64(PNG)
    JPEG_BYTES = "\xFF\xD8\xFF\xE0\x00\x10JFIF\x00\x01".b + ("\0" * 20)
    WEBP_BYTES = "RIFF\x24\x00\x00\x00WEBPVP8 ".b + ("\0" * 20)
    GEMINI = { "data_path" => "candidates.0.content.parts.*.inlineData.data",
               "mime_path" => "candidates.0.content.parts.*.inlineData.mimeType",
               "content_types" => %w[image/png image/jpeg image/webp], "ai_generated" => true, "model_argument" => "path.model",
               "reason_paths" => %w[promptFeedback.blockReason candidates.0.finishReason] }.freeze
    LABEL = "Gemini"

    def encode(bytes) = Base64.strict_encode64(bytes)

    def answer(*parts) = { "candidates" => [ { "content" => { "parts" => parts } } ] }

    def image_part(data: PNG, mime: "image/png") = { "inlineData" => { "mimeType" => mime, "data" => data } }

    def extract(structured, field: GEMINI, provenance: { "ok" => true })
      ResponseFiles.extract(structured, field: field, label: LABEL, provenance: provenance)
    end

    setup do
      @tmpdir = Dir.mktmpdir("response_files_test")
      @original_tmpdir = ENV["TMPDIR"]
      ENV["TMPDIR"] = @tmpdir
    end

    teardown do
      ENV["TMPDIR"] = @original_tmpdir
      FileUtils.remove_entry(@tmpdir)
    end

    def tmp_files = Dir.children(@tmpdir)

    def with_file(extracted)
      yield extracted.file
    ensure
      extracted.file&.io&.close!
    end

    test "the image becomes a file with provenance and the structure keeps placeholders only" do
      document = answer({ "text" => "Here is your image." }, image_part)
      extracted = extract(document)

      with_file(extracted) do |file|
        assert_nil extracted.error
        assert_equal [ "image/png", 70, { "ok" => true } ], [ file.content_type, file.bytes, file.provenance ]
        assert_equal PNG_BYTES, file.io.read
        assert_equal({ "file" => "kept", "bytes" => 70 }, extracted.structured.dig("candidates", 0, "content", "parts", 1, "inlineData", "data"))
        assert_equal "Here is your image.", extracted.structured.dig("candidates", 0, "content", "parts", 0, "text")
        assert_not_includes extracted.structured.to_json, PNG[0, 30]
      end
    end

    test "the input document is left as it was" do
      document = answer(image_part)
      with_file(extract(document)) { |_| assert_equal PNG, document.dig("candidates", 0, "content", "parts", 0, "inlineData", "data") }
    end

    test "the file is rewound, binary and a Tempfile the caller closes" do
      with_file(extract(answer(image_part))) do |file|
        assert_kind_of Tempfile, file.io
        assert_equal 0, file.io.pos
        assert_equal Encoding::BINARY, file.io.read.encoding
      end
    end

    test "a fixed path without * is read the same way" do
      field = { "data_path" => "data.0.image", "mime_path" => "data.0.type", "content_types" => %w[image/png] }
      extracted = extract({ "data" => [ { "image" => PNG, "type" => "image/png" } ] }, field: field)
      with_file(extracted) do |file|
        assert_equal [ "image/png", 70 ], [ file.content_type, file.bytes ]
        assert_equal({ "data" => [ { "image" => { "file" => "kept", "bytes" => 70 }, "type" => "image/png" } ] }, extracted.structured)
      end
    end

    test "a text part before the image is skipped: * is the first item where the rest of the path is a String" do
      with_file(extract(answer({ "text" => "one" }, { "text" => "two" }, { "inlineData" => { "mimeType" => "image/png" } }, image_part))) do |file|
        assert_equal 70, file.bytes
      end
    end

    test "every match is removed and only the first is decoded" do
      other = encode(JPEG_BYTES)
      extracted = extract(answer(image_part, image_part(data: other, mime: "image/jpeg"), image_part(data: other, mime: "image/jpeg")))
      with_file(extracted) do |file|
        assert_equal "image/png", file.content_type
        flags = extracted.structured.dig("candidates", 0, "content", "parts").map { |part| part.dig("inlineData", "data") }
        assert_equal [ { "file" => "kept", "bytes" => 70 }, { "file" => "dropped", "bytes" => JPEG_BYTES.bytesize }, { "file" => "dropped", "bytes" => JPEG_BYTES.bytesize } ], flags
        assert_not_includes extracted.structured.to_json, other[0, 20]
      end
    end

    test "a second copy of the data outside the declared array is dropped too" do
      document = answer(image_part)
      document["candidates"] << { "content" => { "parts" => [ { "backup" => PNG * 40 } ] } }
      document["blob"] = { PNG * 40 => 1, "list" => [ PNG * 40, "short" ] }
      extracted = extract(document)
      with_file(extracted) do |_|
        assert_not_includes extracted.structured.to_json, PNG[0, 30]
        assert_equal({ "omitted" => "data" }, extracted.structured.dig("candidates", 1, "content", "parts", 0, "backup"))
        assert_equal "short", extracted.structured.dig("blob", "list", 1)
      end
    end

    test "a long key is renamed without colliding with a real key of that name" do
      document = answer(image_part)
      document["blob"] = { "[omitted key 0]" => "real", PNG * 40 => 1, "[omitted key 1]" => "also real" }
      extracted = extract(document)
      with_file(extracted) do |_|
        blob = extracted.structured["blob"]
        assert_equal 3, blob.size
        assert_equal [ "real", "also real" ], blob.values_at("[omitted key 0]", "[omitted key 1]")
        assert_equal [ 1 ], blob.except("[omitted key 0]", "[omitted key 1]").values
        assert_not_includes extracted.structured.to_json, PNG[0, 30]
        assert(blob.keys.all? { |key| key.length < 40 })
      end
    end

    test "thousands of long keys in one object are renamed in linear time and without collisions" do
      document = answer(image_part)
      keys = Array.new(20_000) { |index| "k#{index}".ljust(300, "x") }
      blob = keys.to_h { |key| [ key, key.length ] }
      blob["[omitted key 0]"] = "real"
      blob["[omitted key 7]"] = "also real"
      document["blob"] = blob
      extracted = nil
      elapsed = Benchmark.realtime { extracted = extract(document) }
      with_file(extracted) do |_|
        swept = extracted.structured["blob"]
        assert_equal 20_002, swept.size
        assert_equal [ "real", "also real" ], swept.values_at("[omitted key 0]", "[omitted key 7]")
        assert_equal [ 300 ], swept.except("[omitted key 0]", "[omitted key 7]").values.uniq
        assert_operator elapsed, :<, 3.0
      end
    end

    test "many keys, omitted strings and parts are swept in linear time" do
      text = "word " * 300
      document = answer(*Array.new(5_000) { image_part })
      document["items"] = Array.new(20_000) { |index| { "id#{index}" => 1, "p" => PNG * 12 } } + Array.new(2_000) { text }
      document["flat"] = Array.new(100_000) { |index| [ "k#{index}", index ] }.to_h
      extracted = nil
      elapsed = Benchmark.realtime { extracted = extract(document) }
      with_file(extracted) do |file|
        assert_equal 70, file.bytes
        assert_equal 100_000, extracted.structured["flat"].size
        assert_equal({ "omitted" => "data" }, extracted.structured.dig("items", 0, "p"))
        assert_operator elapsed, :<, 5.0
      end
    end

    test "scrubbing an invalid key never merges it with another key" do
      document = answer(image_part)
      document["blob"] = { "a\xFF".dup.force_encoding("UTF-8") => 1, "a\uFFFD" => 2, "b\xFF".dup.force_encoding("UTF-8") => 3, "a\xFE".dup.force_encoding("UTF-8") => 4 }
      extracted = extract(document)
      with_file(extracted) do |_|
        swept = extracted.structured["blob"]
        assert_equal 4, swept.size
        assert_equal 2, swept["a\uFFFD"]
        assert_equal [ 1, 2, 3, 4 ], swept.values.sort
        assert(swept.keys.all?(&:valid_encoding?))
      end
    end

    test "invalid UTF-8 in a string never raises: it is scrubbed in the reason, the sweep and the declared type" do
      bad = "bad \xFF text".dup.force_encoding("UTF-8")
      assert_equal "Gemini answered without an image: bad \uFFFD text", extract(answer({ "text" => bad })).error
      long = "#{'a' * 1_100}\xFF".dup.force_encoding("UTF-8")
      with_file(extract(answer({ "text" => bad }, image_part, { "other" => long, long => 1 }))) { |file| assert_equal 70, file.bytes }
      refused = extract(answer(image_part(mime: bad)))
      assert_nil refused.file
      assert_match(/\AGemini sent .*, not PNG, JPEG or WebP\z/, refused.error)
    end

    test "an answer nested deeper than the parse limit is refused when called directly" do
      deep = answer(image_part)
      deep["x"] = (1..25).reduce("leaf") { |inner, _| [ inner ] }
      extracted = extract(deep)
      assert_equal [ nil, nil, "Gemini sent an answer nested too deeply" ], [ extracted.file, extracted.structured, extracted.error ]
      assert_empty tmp_files
    end

    test "an answer that is mostly other text is refused" do
      document = answer(image_part, { "text" => "lorem ipsum " * 1_000_000 })
      extracted = extract(document)
      assert_nil extracted.file
      assert_nil extracted.structured
      assert_equal "Gemini answered with more than 10 MB of text besides the image", extracted.error
      assert_empty tmp_files
    end

    test "provenance is returned as given" do
      with_file(extract(answer(image_part), provenance: { "generated_by" => "G / op" })) { |file| assert_equal({ "generated_by" => "G / op" }, file.provenance) }
    end

    test "jpeg and webp are accepted and the sniffed type is the file's type" do
      with_file(extract(answer(image_part(data: encode(JPEG_BYTES), mime: "image/jpeg")))) { |file| assert_equal "image/jpeg", file.content_type }
      with_file(extract(answer(image_part(data: encode(WEBP_BYTES), mime: "image/webp")))) { |file| assert_equal "image/webp", file.content_type }
      with_file(extract(answer(image_part(data: encode(JPEG_BYTES), mime: "image/png")))) { |file| assert_equal "image/jpeg", file.content_type }
    end

    test "the declared type may carry parameters and any case" do
      %w[IMAGE/PNG image/png;charset=binary].each do |mime|
        with_file(extract(answer(image_part(mime: " #{mime} ")))) { |file| assert_equal "image/png", file.content_type, mime }
      end
    end

    test "no declared mime path means only the sniff decides" do
      field = GEMINI.except("mime_path")
      with_file(extract(answer(image_part(mime: "text/html")), field: field)) { |file| assert_equal "image/png", file.content_type }
    end

    test "a payload can't pass a non-image off by its own label or by an octet stream" do
      random = Random.new(7).bytes(64)
      {
        "svg" => [ %(<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>), "image/svg+xml" ],
        "gif polyglot" => [ "GIF89a<html><script>alert(1)</script>", "image/gif" ],
        "html" => [ "<!DOCTYPE html><html><script>alert(1)</script></html>", "text/html" ],
        "pdf" => [ "%PDF-1.7\n1 0 obj", "application/pdf" ],
        "unknown bytes" => [ random, "application/octet-stream" ],
        "a single null byte" => [ "\0", "application/octet-stream" ]
      }.each do |label, (bytes, sniffed)|
        extracted = extract(answer(image_part(data: encode(bytes), mime: "image/png")))
        assert_nil extracted.file, label
        assert_nil extracted.structured, label
        assert_equal "Gemini sent a file that looks like #{sniffed}, not PNG, JPEG or WebP", extracted.error, label
      end
      assert_empty tmp_files
    end

    test "a type the declaration did not list is refused even when the sniff finds a valid image" do
      field = GEMINI.merge("content_types" => %w[image/png])
      extracted = extract(answer(image_part(data: encode(JPEG_BYTES), mime: "image/jpeg")), field: field.except("mime_path"))
      assert_nil extracted.file
      assert_equal "Gemini sent a file that looks like image/jpeg, not PNG, JPEG or WebP", extracted.error
      assert_empty tmp_files
    end

    test "text that is not strict base64 is refused whatever follows" do
      {
        "not base64" => "%%%not-base64%%%",
        "truncated" => PNG[0..-3],
        "one char short" => PNG[0..-2],
        "line breaks" => PNG.scan(/.{1,20}/).join("\n"),
        "trailing newline" => "#{PNG}\n",
        "leading space" => " #{PNG}",
        "crlf inside" => PNG.sub("AAAA", "AA\r\nAA"),
        "url-safe alphabet" => PNG.tr("+/", "-_").sub("RU5E", "R-5E"),
        "padding in the middle" => "#{PNG[0, 8]}==#{PNG[8..]}",
        "non ascii" => PNG.sub("AAAA", "ÄÄÄÄ"),
        "null byte" => PNG.sub("AAAA", "AA\0A")
      }.each do |label, data|
        extracted = extract(answer(image_part(data: data)))
        assert_equal [ nil, nil, "Gemini sent an image that is not valid base64" ], [ extracted.file, extracted.structured, extracted.error ], label
      end
      assert_empty tmp_files
    end

    test "padding that ends a chunk in the middle of the data is refused" do
      first = encode(PNG_BYTES + ("\0" * (49_150 - PNG_BYTES.bytesize)))
      assert_equal [ 65_536, "==" ], [ first.length, first[-2..] ]
      extracted = extract(answer(image_part(data: first + PNG)))
      assert_equal [ nil, nil, "Gemini sent an image that is not valid base64" ], [ extracted.file, extracted.structured, extracted.error ]
      assert_empty tmp_files
    end

    test "a declared type outside the list or with control characters is refused and echoed safely" do
      {
        "image/svg+xml" => %("image/svg+xml"),
        "image/gif" => %("image/gif"),
        "text/html" => %("text/html"),
        "image/png\r\nX-Evil: 1" => %("image/png\\r\\nx-evil: 1"),
        "image/png\u0000" => %("image/png\\u0000"),
        ("a" * 300) => %("#{'a' * 99})
      }.each do |mime, shown|
        extracted = extract(answer(image_part(mime: mime)))
        assert_equal [ nil, nil, "Gemini sent #{shown}, not PNG, JPEG or WebP" ], [ extracted.file, extracted.structured, extracted.error ], mime
      end
      assert_empty tmp_files
    end

    test "a declared type that is missing or not a string is refused" do
      [ nil, 7, { "x" => "image/png" }, [ "image/png" ] ].each do |mime|
        extracted = extract(answer(image_part(mime: mime)))
        assert_nil extracted.file
        assert_match(/\AGemini sent .*, not PNG, JPEG or WebP\z/, extracted.error)
      end
      missing = extract(answer({ "inlineData" => { "data" => PNG } }))
      assert_equal "Gemini sent nil, not PNG, JPEG or WebP", missing.error
    end

    test "an answer without an image says why: the first text part, else the first declared reason" do
      blocked = extract({ "promptFeedback" => { "blockReason" => "SAFETY" } })
      assert_equal [ nil, nil, "Gemini answered without an image: SAFETY" ], [ blocked.file, blocked.structured, blocked.error ]
      assert_equal "Gemini answered without an image: I can't draw that.", extract(answer({ "text" => "I can't draw that." }, { "text" => "second" })).error
      finished = answer({ "other" => 1 }).tap { |document| document["candidates"][0]["finishReason"] = "IMAGE_SAFETY" }
      assert_equal "Gemini answered without an image: IMAGE_SAFETY", extract(finished, field: GEMINI.merge("reason_paths" => %w[nope candidates.0.finishReason])).error
      assert_equal "Gemini answered without an image: SAFETY", extract({ "promptFeedback" => { "blockReason" => " " }, "x" => { "r" => "SAFETY" } }, field: GEMINI.merge("reason_paths" => %w[promptFeedback.blockReason x.r])).error
      assert_equal "Gemini answered without an image", extract({}).error
      assert_equal "Gemini answered without an image", extract(answer({ "other" => 1 })).error
      assert_equal "Gemini answered without an image", extract([]).error
      assert_equal "Gemini answered without an image", extract("text").error
    end

    test "a reason is cut to 500 characters and never carries base64 or control characters" do
      long = extract(answer({ "text" => "abcdef " * 200 })).error
      assert_equal "Gemini answered without an image: ".length + 500, long.length
      hostile = extract(answer({ "text" => "see #{PNG * 30} end\r\n\u0007X-Evil: 1\u0000" }))
      assert_equal "Gemini answered without an image: see [data omitted] end X-Evil: 1", hostile.error
      reason_is_the_data = extract(answer(image_part(data: "")), field: GEMINI.merge("reason_paths" => %w[candidates.0.content.parts.0.inlineData.data]))
      assert_equal "Gemini answered without an image", reason_is_the_data.error
      as_data = extract({ "r" => PNG * 30 }, field: GEMINI.merge("reason_paths" => %w[r]))
      assert_equal "Gemini answered without an image: [data omitted]", as_data.error
    end

    test "an empty string is not an image" do
      extracted = extract(answer(image_part(data: "")))
      assert_equal "Gemini answered without an image", extracted.error
      with_file(extract(answer(image_part(data: ""), image_part))) { |file| assert_equal 70, file.bytes }
    end

    test "a data path that points at a hash, an array or a scalar is not an image" do
      [ { "x" => PNG }, [ PNG ], 5, true, nil ].each do |value|
        extracted = extract(answer({ "inlineData" => { "mimeType" => "image/png", "data" => value } }))
        assert_equal [ nil, nil, "Gemini answered without an image" ], [ extracted.file, extracted.structured, extracted.error ], value.inspect
      end
      assert_empty tmp_files
    end

    test "a path never calls a method by name, treats numbers as indexes of arrays only and survives huge numbers" do
      field = { "data_path" => "a.length", "content_types" => %w[image/png] }
      assert_equal "Gemini answered without an image", extract({ "a" => PNG }, field: field).error
      assert_equal "Gemini answered without an image", extract({ "a" => [ PNG ] }, field: field.merge("data_path" => "a.first")).error
      assert_equal "Gemini answered without an image", extract({ "a" => { "x" => PNG } }, field: field.merge("data_path" => "a.keys")).error
      assert_equal "Gemini answered without an image", extract({ "a" => [ PNG ] }, field: field.merge("data_path" => "a.99999999999999999999999")).error
      assert_equal "Gemini answered without an image", extract({ "a" => [ PNG ] }, field: field.merge("data_path" => "a.-1")).error
      assert_equal "Gemini answered without an image", extract({ "a" => [ PNG ] }, field: field.merge("data_path" => "a.0.b")).error
      assert_equal "Gemini answered without an image", extract({ "a" => { "x" => [ PNG ] } }, field: field.merge("data_path" => "a.x.*")).error
      with_file(extract({ "a" => { "0" => PNG } }, field: field.merge("data_path" => "a.0"))) { |file| assert_equal 70, file.bytes }
      with_file(extract({ "a" => [ PNG ] }, field: field.merge("data_path" => "a.0"))) { |file| assert_equal 70, file.bytes }
    end

    test "a stored declaration that bypassed validation finds nothing rather than raising" do
      hostile = [ "__proto__.x", "constructor.x", "a.*", "*", "a b", "a..b", "", nil, 7, [ "a" ], "a.*.b.*.c" ]
      hostile.each do |path|
        extracted = extract({ "__proto__" => { "x" => PNG }, "constructor" => { "x" => PNG }, "a" => [ PNG ] }, field: GEMINI.except("mime_path").merge("data_path" => path))
        assert_equal [ nil, nil, "Gemini answered without an image" ], [ extracted.file, extracted.structured, extracted.error ], path.inspect
      end
      bad_mime = extract(answer(image_part), field: GEMINI.merge("mime_path" => "a.*"))
      assert_equal "Gemini answered without an image", bad_mime.error
      assert_equal "Gemini answered without an image", extract(answer(image_part), field: GEMINI.merge("content_types" => [ "image/svg+xml" ])).error
      assert_equal "Gemini answered without an image", extract(answer(image_part), field: nil).error
    end

    test "a duplicate key keeps the last value and leaves no trace of the first" do
      document = JSON.parse(%({"inlineData":{"mimeType":"image/png","data":"#{PNG * 3}","data":"#{PNG}"}}), allow_duplicate_key: true)
      field = { "data_path" => "inlineData.data", "mime_path" => "inlineData.mimeType", "content_types" => %w[image/png] }
      extracted = extract(document, field: field)
      with_file(extracted) do |file|
        assert_equal 70, file.bytes
        assert_not_includes extracted.structured.to_json, PNG[0, 20]
      end
    end

    test "decoding in chunks gives the same bytes at every boundary" do
      sizes = [ 1, 2, 3, 49_081, 49_082, 49_083, 98_233, 98_234, 98_235, 300_001 ]
      sizes.each do |size|
        bytes = PNG_BYTES + Random.new(size).bytes(size)
        with_file(extract(answer(image_part(data: encode(bytes))))) do |file|
          assert_equal [ bytes.bytesize, Digest::SHA256.hexdigest(bytes) ], [ file.bytes, Digest::SHA256.hexdigest(file.io.read) ], size
        end
      end
    end

    test "provenance names the connector and operation and reads the model from the arguments" do
      connector = build_stubbed(:api_connector, name: "Gemini")
      operation = build_stubbed(:api_operation, api_connector: connector, name: "generate_image", response_files: [ GEMINI ])
      arguments = { "path" => { "model" => "gemini-2.5-flash-image" } }
      assert_equal({ "generated_by" => "Gemini / generate_image", "model" => "gemini-2.5-flash-image", "ai_generated" => true },
                   ResponseFiles.provenance(operation, arguments))
      plain = build_stubbed(:api_operation, api_connector: connector, name: "generate_image",
                                            response_files: [ GEMINI.except("ai_generated", "model_argument") ])
      assert_equal({ "generated_by" => "Gemini / generate_image", "model" => nil, "ai_generated" => false }, ResponseFiles.provenance(plain, arguments))
    end

    test "the model is nil when the argument is missing or not a short string" do
      connector = build_stubbed(:api_connector, name: "Gemini")
      operation = build_stubbed(:api_operation, api_connector: connector, name: "generate_image", response_files: [ GEMINI ])
      [ {}, { "path" => {} }, { "path" => { "model" => 5 } }, { "path" => { "model" => { "a" => 1 } } }, { "path" => { "model" => "" } },
        { "path" => { "model" => "m" * 101 } }, { "path" => { "model" => "gem\r\nini" } },
        { "path" => { "model" => "gem\u202Eini" } }, { "path" => { "model" => "gem\u200Bini" } }, { "path" => "x" }, nil ].each do |arguments|
        assert_nil ResponseFiles.provenance(operation, arguments)["model"], arguments.inspect
      end
      assert_equal "m" * 100, ResponseFiles.provenance(operation, { "path" => { "model" => "m" * 100 } })["model"]
    end

    test "the model is nil when the argument holds a file link" do
      connector = build_stubbed(:api_connector, name: "Gemini")
      operation = build_stubbed(:api_operation, api_connector: connector, name: "generate_image", response_files: [ GEMINI ])
      token = "A" * AssetLink::TOKEN_LENGTH
      [ "https://flow.example.com/l/#{token}", "https%3A%2F%2Fflow.example.com%2Fl%2F#{token}", "x/l/#{token}" ].each do |model|
        assert_nil ResponseFiles.provenance(operation, { "path" => { "model" => model } })["model"], model
      end
    end
  end
end
