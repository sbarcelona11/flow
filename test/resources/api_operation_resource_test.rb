# frozen_string_literal: true

require "test_helper"

class ApiOperationResourceTest < ActiveSupport::TestCase
  test "an operation with a file field exposes its summary, any other operation none" do
    file = [ { "data_path" => "image", "content_types" => %w[image/png], "ai_generated" => true } ]
    declared = build(:api_operation, http_method: "POST", effect: "write", response_files: file)

    json = ApiOperationResource.new(declared).to_h.deep_stringify_keys

    assert_equal({ "contentTypes" => %w[image/png], "maxBytes" => 20.megabytes, "aiGenerated" => true }, json["responseFile"])
    assert_nil ApiOperationResource.new(build(:api_operation)).to_h.deep_stringify_keys["responseFile"]
  end
end
