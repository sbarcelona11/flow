# frozen_string_literal: true

require "test_helper"

class WorkflowRunAssetResourceTest < ActiveSupport::TestCase
  setup do
    @run = create(:workflow_run)
  end

  test "provenance is exposed camelized" do
    asset = create(:workflow_run_asset, workflow_run: @run, provenance: {
                     "generated_by" => "google-gemini-image/generate_image",
                     "model" => "gemini-x",
                     "ai_generated" => true
                   })

    assert_equal({ "generatedBy" => "google-gemini-image/generate_image", "model" => "gemini-x", "aiGenerated" => true },
                 WorkflowRunAssetResource.new(asset).to_h["provenance"])
  end

  test "an asset without provenance exposes nil" do
    asset = create(:workflow_run_asset, workflow_run: @run)

    assert WorkflowRunAssetResource.new(asset).to_h.key?("provenance")
    assert_nil WorkflowRunAssetResource.new(asset).to_h["provenance"]
  end
end
