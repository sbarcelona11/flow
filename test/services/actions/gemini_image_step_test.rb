# frozen_string_literal: true

require "test_helper"

module Actions
  class GeminiImageStepTest < ActionDispatch::IntegrationTest
    include CompositeHelper

    PACKAGE = Rails.root.join("catalog/templates/aixle-connectors/google-gemini-image")
    PROMPT = "a red kite over a beach"
    MODEL = "gemini-2.5-flash-image"
    LABEL = { "generatedBy" => "Gemini / generate_image", "model" => MODEL, "aiGenerated" => true }.freeze
    USE_SCHEMA = { "type" => "object", "properties" => { "query" => { "type" => "object" } } }.freeze
    USE_CONFIG = { "type" => "object", "properties" => { "query" => { "x-type" => "aixle/string@1" } } }.freeze

    setup do
      @company = create(:company)
      @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
      @project = create(:project, company: @company, owner: @user)
      @workflow = create(:workflow, scope: @project, name: "Pictures")
      enable_company_feature(:workflow_action_steps, @company)
      enable_company_feature(:automations_canvas, @company)
      install_gemini
      @prompt_step = create(:step, workflow: @workflow, name: "Write the prompt", position: 1, output_asset_specs: [ { "name" => "prompt.md" } ])
      @image_step = Modules::BlockInsertion.call(project: @project, workflow: @workflow, ref: "aixle-connectors/gemini-generate-image@1",
                                                 stored: true, bindings: bindings).steps.first
      @image_step.update!(depends_on_step_ids: [ @prompt_step.id ])
      @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
      write_prompt
      @image_run = create(:step_run, workflow_run: @run, step: @image_step)
      sign_in_as(@user)
    end

    def install_gemini
      version = record_version(Templates::Package.from_directory(PACKAGE))
      Templates::Installer.new(package_version: version, user: @user, target: { project: @project }, idempotency_key: "gemini-whole",
                               secrets: { "GEMINI_API_KEY" => "g-key-1" }).apply
      @connector = ApiConnector.for_project(@project).find_by!(name: "Gemini")
      @operation = @connector.api_operations.find_by!(name: "generate_image")
      [ @connector, @operation, ModuleDefinition.for_project(@project).find_by!(kind: "block") ].each do |row|
        row.update_columns(reviewed_at: Time.current, enabled: true)
      end
    end

    def bindings
      { "path" => { "model" => MODEL },
        "body" => { "contents" => [ { "parts" => [ { "text" => "{{output:#{@prompt_step.id}:prompt.md}}" } ] } ] } }
    end

    def sent_arguments
      { "path" => { "model" => MODEL }, "body" => { "contents" => [ { "parts" => [ { "text" => PROMPT } ] } ] } }
    end

    def write_prompt
      prompt_run = create(:step_run, workflow_run: @run, step: @prompt_step, state: :completed)
      OutputWriter.write!(step_run: prompt_run, name: "prompt.md", payload: PROMPT)
    end

    def googles_answer(arguments)
      extracted = Rest::ResponseFiles.extract(JSON.parse(file_fixture("gemini/image.json").read), field: @operation.response_file,
                                                                                                  label: @connector.name,
                                                                                                  provenance: Rest::ResponseFiles.provenance(@operation, arguments))
      assert_nil extracted.error
      Rest::OperationCaller::Result.new(ok: true, structured: extracted.structured, file: extracted.file, status: 200)
    end

    def start
      Rest::OperationCaller.expects(:call).with(operation: @operation, arguments: sent_arguments, project: @project)
                           .returns(googles_answer(sent_arguments))
      Pipeline.start(step_run: @image_run, kind_config: @image_step.kind_config, depends_on_step_ids: [ @prompt_step.id ])
    end

    teardown { Bullet.enable = true }

    def asset = @image_run.reload.produced_workflow_run_assets.sole

    def type_mismatches
      DataFlow::Check.for_workflow(@workflow.reload, project: @project).issues.select { |issue| issue.code == "type_mismatch" }
    end

    test "a prompt from an agent becomes an AI-generated image.png that only file inputs can read" do
      assert_equal "done", start["mode"]

      assert_equal [ "image.png", "image/png", true, 70 ], [ asset.name, asset.content_type, asset.provenance["ai_generated"], asset.file_size ]
      assert_equal Base64.strict_decode64(file_fixture("gemini/image.json").read[/"data":"([^"]+)"/, 1]), asset.file.read
      assert_equal LABEL, WorkflowRunAssetResource.new(asset).to_h["provenance"]
      assert_equal "completed", @image_run.state

      text_consumer = create(:api_connector, scope: @project, name: "notes")
      text_operation = create(:api_operation, api_connector: text_consumer, name: "post_text", http_method: "POST", path: "/text",
                                              effect: "write", input_schema: USE_SCHEMA)
      stamp_composite({ "kind" => "block", "namespace" => "acme", "slug" => "use-text", "version" => 1, "label" => "use-text",
                        "executor" => "action", "uses" => { "transport" => "rest", "connection" => "notes", "operation" => text_operation.name },
                        "ports" => { "in" => {}, "out" => { "done" => "aixle/string@1" } }, "config" => USE_CONFIG })
      Modules::BlockInsertion.call(project: @project, workflow: @workflow, ref: "acme/use-text@1", stored: true,
                                   bindings: { "query" => "{{output:#{@image_step.id}:image.png}}" })
      assert_equal 1, type_mismatches.size
    end

    test "the run page hands the badge its label" do
      start

      Bullet.enable = false # the page's own sub_steps eager load trips the unused-eager-load check once a run has steps
      get company_project_workflow_run_path(@project, @run)

      assert_inertia_props do |props|
        props[:assets].find { |a| a[:name] == "image.png" }[:provenance] == LABEL
      end
    end

    test "promoting the image keeps the label on the project asset" do
      start

      promoted = AssetExportService.new(asset, project: @project, user: @user).export!(folder: nil)[:asset].reload

      assert_equal LABEL, AssetResource.new(promoted).to_h["latestVersion"]["provenance"]
    end
  end
end
