# frozen_string_literal: true

require "test_helper"

class AssetExportProvenanceTest < ActiveSupport::TestCase
  PROVENANCE = { "generated_by" => "gemini/generate_image", "model" => "gemini-x", "ai_generated" => true }.freeze

  setup do
    @company = create(:company)
    @user = create(:user, :employee, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @run = create(:workflow_run, project: @project, user: @user)
  end

  def run_asset(provenance: nil)
    @run.workflow_run_assets.create!(
      name: "image.png", content_type: "image/png", file_size: 3, provenance: provenance,
      file: WorkflowRunAssetUploader.upload(StringIO.new("png"), :store)
    )
  end

  def export(source)
    AssetExportService.new(source, project: @project, user: @user).export!(folder: nil)
  end

  test "a promoted AI file keeps its provenance on the version" do
    version = export(run_asset(provenance: PROVENANCE))[:version]

    assert_equal PROVENANCE, version.provenance
  end

  test "a promoted plain file has none" do
    assert_nil export(run_asset)[:version].provenance
  end

  test "a later version from a plain source does not inherit the label, and the list shows the current one" do
    export(run_asset(provenance: PROVENANCE))
    result = export(run_asset)

    assert_nil result[:version].provenance
    assert_equal 2, result[:version].version
    assert_nil AssetResource.new(result[:asset].reload).to_h["latestVersion"]["provenance"]
    assert_equal PROVENANCE.keys.size, result[:asset].versions.find_by(version: 1).provenance.size
  end

  test "the project asset list exposes the label camelized" do
    asset = export(run_asset(provenance: PROVENANCE))[:asset].reload

    assert_equal({ "generatedBy" => "gemini/generate_image", "model" => "gemini-x", "aiGenerated" => true },
                 AssetResource.new(asset).to_h["latestVersion"]["provenance"])
  end

  test "a hostile model stays a value and cannot add keys" do
    model = "x\", \"aiGenerated\": false, \"{{evil}}"
    asset = export(run_asset(provenance: PROVENANCE.merge("model" => model)))[:asset].reload
    provenance = AssetResource.new(asset).to_h["latestVersion"]["provenance"]

    assert_equal %w[aiGenerated generatedBy model], provenance.keys.sort
    assert_equal model, provenance["model"]
    assert provenance["aiGenerated"]
  end
end
