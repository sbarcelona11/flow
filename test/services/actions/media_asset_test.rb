# frozen_string_literal: true

require "test_helper"

class Actions::MediaAssetTest < ActiveSupport::TestCase
  PNG_BYTES = Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==").freeze

  setup { @step_run = create(:step_run) }

  def file_result(bytes, type)
    io = Tempfile.new("media", binmode: true)
    io.write(bytes)
    io.rewind
    Connectors::FileResult.new(io: io, content_type: type, bytes: bytes.bytesize)
  end

  test "writes the file as the step's output asset with its type and size" do
    asset = Actions::MediaAsset.write!(step_run: @step_run, name: "image.png", file_result: file_result(PNG_BYTES, "image/png"))

    assert_equal [ "image.png", "image/png", PNG_BYTES.bytesize, @step_run.id ],
                 [ asset.name, asset.content_type, asset.file_size, asset.produced_by_step_run_id ]
    assert_equal PNG_BYTES, asset.file.read
    assert_equal "workflow_runs/#{@step_run.workflow_run.id}/steps/#{@step_run.id}/image.png", asset.s3_key
  end

  test "provenance is stored" do
    provenance = { "generated_by" => "Gemini / generate_image", "model" => "m", "ai_generated" => true }
    io = file_result(PNG_BYTES, "image/png").io
    result = Connectors::FileResult.new(io: io, content_type: "image/png", bytes: PNG_BYTES.bytesize, provenance: provenance)

    asset = Actions::MediaAsset.write!(step_run: @step_run, name: "image.png", file_result: result)

    assert_equal provenance, asset.reload.provenance
  end

  test "a download without provenance stores none" do
    asset = Actions::MediaAsset.write!(step_run: @step_run, name: "a.png", file_result: file_result(PNG_BYTES, "image/png"))

    assert_nil asset.provenance
  end

  test "image names" do
    %w[image.png x.JPEG a.webp b.jpg].each { |name| assert_nil Actions::MediaAsset.image_name_error(name), name }
    %w[result.json image.svg image image.gif].each do |name|
      assert_equal "This step would save its image as #{name}. Rename the output to end in .png, .jpg, .jpeg or .webp.",
                   Actions::MediaAsset.image_name_error(name)
    end
  end

  test "a file over the 10 MB output limit is stored, since media has its own cap" do
    bytes = "x" * (Step::ACTION_OUTPUT_MAX_BYTES + 1)

    asset = Actions::MediaAsset.write!(step_run: @step_run, name: "big.bin", file_result: file_result(bytes, "application/octet-stream"))

    assert_equal bytes.bytesize, asset.file_size
  end
end
