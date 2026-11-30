# frozen_string_literal: true

require "test_helper"

class Packages::ResponseFileRulesTest < ActiveSupport::TestCase
  Rules = Packages::ResponseFileRules

  GEMINI = { "data_path" => "candidates.0.content.parts.*.inlineData.data", "mime_path" => "candidates.0.content.parts.*.inlineData.mimeType",
             "content_types" => %w[image/png image/jpeg image/webp], "ai_generated" => true, "model_argument" => "path.model",
             "reason_paths" => %w[promptFeedback.blockReason candidates.0.finishReason] }.freeze
  TYPES_MESSAGE = "response_files.0.content_types must list image/png, image/jpeg or image/webp"
  PATH_MESSAGE = "response_files.0.data_path must be a dot path like data.0.image, with at most one * for the first matching item"

  def errors(value, **opts) = Rules.errors(value, **opts)

  test "the Gemini declaration is valid" do
    assert_empty errors([ GEMINI ])
  end

  test "a minimal declaration is valid" do
    assert_empty errors([ { "data_path" => "image", "content_types" => %w[image/png] } ])
  end

  test "a declaration that is not a list of one object says so" do
    assert_equal [ "response_files must be a list with one file field" ], errors([ GEMINI, GEMINI ])
    assert_equal [ "response_files must be a list with one file field" ], errors([])
    assert_equal [ "response_files must be a list with one file field" ], errors(GEMINI)
    assert_equal [ "response_files must be a list with one file field" ], errors(nil)
    assert_equal [ "response_files.0 must be an object" ], errors([ "image" ])
  end

  test "malformed declarations say what is wrong" do
    assert_includes errors([ GEMINI.merge("content_types" => %w[image/svg+xml]) ]), TYPES_MESSAGE
    assert_includes errors([ GEMINI.merge("content_types" => %w[image/gif]) ]), TYPES_MESSAGE
    assert_includes errors([ GEMINI.merge("content_types" => []) ]), TYPES_MESSAGE
    assert_includes errors([ GEMINI.except("content_types") ]), TYPES_MESSAGE
    assert_includes errors([ GEMINI.merge("content_types" => %w[image/png text/html]) ]), TYPES_MESSAGE
    assert_includes errors([ GEMINI.merge("data_path" => "a.*.b.*.c") ]), PATH_MESSAGE
    assert_includes errors([ GEMINI.merge("data_path" => "a b") ]), PATH_MESSAGE
    assert_includes errors([ GEMINI.except("data_path") ]), "response_files.0.data_path is required"
    assert_includes errors([ GEMINI.merge("mime_path" => "x.*.y.*.z") ]), PATH_MESSAGE.sub("data_path", "mime_path")
    assert_includes errors([ GEMINI.merge("mime_path" => "other.*.mimeType") ]), "response_files.0.mime_path must share data_path's path up to *"
    assert_includes errors([ GEMINI.merge("max_bytes" => 41_943_041) ]), "response_files.0.max_bytes must be a whole number from 1 to 41943040"
    assert_includes errors([ GEMINI.merge("max_bytes" => 0) ]), "response_files.0.max_bytes must be a whole number from 1 to 41943040"
    assert_includes errors([ GEMINI.merge("max_bytes" => "20") ]), "response_files.0.max_bytes must be a whole number from 1 to 41943040"
    assert_includes errors([ GEMINI.merge("ai_generated" => "yes") ]), "response_files.0.ai_generated must be true or false"
    assert_includes errors([ GEMINI.merge("model_argument" => "a b") ]).join, "response_files.0.model_argument"
    assert_includes errors([ GEMINI.merge("reason_paths" => []) ]), "response_files.0.reason_paths must list 1 to 3 dot paths"
    assert_includes errors([ GEMINI.merge("reason_paths" => %w[a b c d]) ]), "response_files.0.reason_paths must list 1 to 3 dot paths"
    assert_includes errors([ GEMINI.merge("reason_paths" => %w[a.*]) ]), "response_files.0.reason_paths must list 1 to 3 dot paths"
    assert_includes errors([ GEMINI.merge("required" => true) ]), "response_files.0.required is not a file field setting"
  end

  test "a star stands for an array item, sits in the middle and is used in both paths or neither" do
    star_message = "response_files.0.mime_path must use * where data_path does"
    assert_includes errors([ GEMINI.merge("data_path" => "a.b.*") ]), PATH_MESSAGE
    assert_includes errors([ GEMINI.merge("data_path" => "*") ]), PATH_MESSAGE
    assert_includes errors([ GEMINI.merge("mime_path" => "candidates.0.content.parts.*") ]), PATH_MESSAGE.sub("data_path", "mime_path")
    assert_includes errors([ { "data_path" => "x.y", "mime_path" => "x.*.z", "content_types" => %w[image/png] } ]), star_message
    assert_includes errors([ { "data_path" => "x.*.y", "mime_path" => "x.z", "content_types" => %w[image/png] } ]), star_message
    assert_empty errors([ { "data_path" => "x.y", "mime_path" => "x.z", "content_types" => %w[image/png] } ])
    assert_empty errors([ { "data_path" => "x.*.y", "mime_path" => "x.*.z", "content_types" => %w[image/png] } ])
  end

  test "a file field is for POST operations only" do
    message = "response_files is only for POST operations"
    %w[GET PUT PATCH DELETE].each { |verb| assert_includes errors([ GEMINI ], http_method: verb), message, verb }
    assert_not_includes errors([ GEMINI ], http_method: "POST"), message
    assert_not_includes errors([ GEMINI ]), message
  end

  test "a file field is refused with async or pagination" do
    assert_includes errors([ GEMINI ], async: true), "response_files can't be used with async"
    assert_includes errors([ GEMINI ], pagination: true), "response_files can't be used with pagination"
  end

  test "symbol keys are read as the same keys" do
    assert_empty errors([ GEMINI.symbolize_keys ])
  end

  test "readers clamp and name the extension" do
    assert_equal GEMINI, Rules.field([ GEMINI ])
    assert_nil Rules.field(nil)
    assert_nil Rules.field([ GEMINI, GEMINI ])
    assert_equal 20.megabytes, Rules.max_bytes([ GEMINI ])
    assert_equal 5, Rules.max_bytes([ GEMINI.merge("max_bytes" => 5) ])
    assert_equal 40.megabytes, Rules.max_bytes([ GEMINI.merge("max_bytes" => 100.megabytes) ])
    assert_equal 20.megabytes, Rules.max_bytes([ GEMINI.merge("max_bytes" => -3) ])
    assert_equal 20.megabytes, Rules.max_bytes([ GEMINI.merge("max_bytes" => "big") ])
    assert_equal ".jpg", Rules.extension([ GEMINI.merge("content_types" => %w[image/jpeg]) ])
    assert_equal ".png", Rules.extension([ GEMINI ])
    assert_nil Rules.extension(nil)
  end

  test "the summary is what an install screen shows" do
    assert_equal({ content_types: %w[image/png image/jpeg image/webp], max_bytes: 20.megabytes, ai_generated: true }, Rules.summary([ GEMINI ]))
    assert_equal({ content_types: %w[image/png], max_bytes: 5, ai_generated: false },
                 Rules.summary([ { "data_path" => "image", "content_types" => %w[image/png], "max_bytes" => 5 } ]))
    assert_nil Rules.summary(nil)
  end

  test "an output name must end in an extension of a declared type" do
    assert_nil Rules.output_name_error(nil, "result.json")
    assert_nil Rules.output_name_error([ GEMINI ], "image.webp")
    assert_nil Rules.output_name_error([ GEMINI ], "image.jpg")
    assert_equal "output_name must end in .png, .jpg, .jpeg, .webp for an operation that returns an image", Rules.output_name_error([ GEMINI ], "result.json")
    assert_equal "output_name must end in .png for an operation that returns an image",
                 Rules.output_name_error([ GEMINI.merge("content_types" => %w[image/png]) ], "image.jpg")
  end

  test "a path never names __proto__, constructor or prototype" do
    %w[a.__proto__.b constructor.x a.prototype].each do |path|
      assert_includes errors([ GEMINI.merge("data_path" => path, "mime_path" => nil).compact ]), PATH_MESSAGE, path
    end
    assert_empty errors([ GEMINI.merge("data_path" => "candidates.0.content.parts.*.inlineData.data") ])
  end
end
