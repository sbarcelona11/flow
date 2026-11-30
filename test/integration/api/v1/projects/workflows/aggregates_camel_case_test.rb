# frozen_string_literal: true

require "test_helper"

# The builder posts camelCase JSON; ApplicationController#underscore_params turns it into the snake_case the
# permit lists name. These tests send the payload as the UI builds it, so a field the permit list or the
# rewrite drops fails here and not only in a browser journey.
class Api::V1::Projects::Workflows::AggregatesCamelCaseTest < ActionDispatch::IntegrationTest
  include FeatureFlagsHelper

  setup do
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    @workflow = create(:workflow, scope: @project, name: "Release")
    @build = create(:step, workflow: @workflow, name: "Build", position: 1)
    sign_in_as(@owner)
  end

  def save(steps: [ { id: @build.id, name: "Build" } ], config: nil)
    aggregate = { name: "Release", steps: steps }
    aggregate[:config] = config if config
    put api_v1_project_workflow_aggregate_path(@project, @workflow),
        params: { baseVersion: @workflow.reload.current_version_number, aggregate: aggregate }, as: :json
  end

  # A refused save reads none of the rows the sync preloaded, which Bullet reports as an unused eager load.
  def without_bullet
    Bullet.enable = false
    yield
  ensure
    Bullet.enable = true
  end

  def stored_step(name) = @workflow.steps.not_deleted.find_by!(name: name)

  test "run inputs from the editor round-trip with a false and a decimal default, clear with an empty list, and refuse a bad name" do
    inputs = [
      { name: "amount", label: "Amount", type: "aixle/number@1", required: false, default: 1.5 },
      { name: "ok", label: "OK", type: "aixle/boolean@1", required: false, default: false },
      { name: "since", label: "Since", type: "aixle/date@1", required: true }
    ]
    save(config: { inputs: inputs })

    assert_response :success
    assert_equal inputs.map(&:stringify_keys), @workflow.reload.config["inputs"]

    post check_api_v1_project_workflow_aggregate_path(@project, @workflow),
         params: { aggregate: { name: "Release", config: { inputs: inputs }, steps: [ { id: @build.id, name: "Build" } ] } }, as: :json
    assert_response :success

    save(config: { inputs: [] })
    assert_response :success
    assert_equal [], @workflow.reload.config["inputs"]

    save(config: { inputs: [ { name: "Region", label: "Region", type: "aixle/string@1", required: false } ] })
    assert_response :unprocessable_entity
    assert_includes response.body, "the name must be lowercase"
  end

  test "an approval saves its revisions limit and a team of the project as reviewer from camelCase JSON, and refuses others" do
    team = create(:project_team, project: @project, name: "Planner")
    other_team = create(:project_team, project: create(:project, company: @company, owner: @owner), name: "Elsewhere")
    approval = lambda do |config|
      [ { id: @build.id, name: "Build" }, { key: "new-1", name: "Sign off", kind: "approval", dependsOnStepIds: [ @build.id ], kindConfig: config } ]
    end

    save(steps: approval.call(timeoutSeconds: 7200, maxRevisions: 2, allowEdit: true, notify: false, reviewers: [ { type: "team", id: team.id } ]))

    assert_response :success
    assert_equal [ 7200, 2, true, false, [ { "type" => "team", "id" => team.id } ] ],
                 stored_step("Sign off").kind_config.values_at("timeout_seconds", "max_revisions", "allow_edit", "notify", "reviewers")

    without_bullet do
      save(steps: approval.call(maxRevisions: 6))
      assert_response :unprocessable_entity

      save(steps: approval.call(reviewers: [ { type: "team", id: other_team.id } ]))
      assert_response :unprocessable_entity
    end
  end

  test "a wait step saves delaySeconds or untilContextKey from camelCase JSON, and switching mode drops the other key" do
    wait = ->(config) { [ { id: @build.id, name: "Build" }, { key: "new-1", name: "Pause", kind: "wait", dependsOnStepIds: [ @build.id ], kindConfig: config } ] }

    save(steps: wait.call(untilContextKey: "input.ready_at"))
    assert_response :success
    assert_equal [ nil, "input.ready_at" ], stored_step("Pause").kind_config.values_at("delay_seconds", "until_context_key")

    pause = stored_step("Pause")
    save(steps: [ { id: @build.id, name: "Build" }, { id: pause.id, name: "Pause", kind: "wait", dependsOnStepIds: [ @build.id ], kindConfig: { delaySeconds: 3600 } } ])
    assert_response :success
    assert_equal [ 3600, nil ], pause.reload.kind_config.values_at("delay_seconds", "until_context_key")
  end

  test "data-step settings in camelCase are stored: secretPrefix, secretHeader, outputFormat, maxBytes" do
    enable_company_feature(:workflow_action_steps, @company)
    @project.update!(settings: @project.settings.merge("http_allowed_hosts" => [ "api.example.com" ]))
    secret = create(:config_item, :secret, scope: @project, name: "API_TOKEN")
    save(steps: [
      { id: @build.id, name: "Build" },
      { key: "new-1", name: "Shape", kind: "action",
        kindConfig: { target: "transform", expression: "region", outputFormat: "text", outputName: "result.txt", effect: "read",
                      arguments: { region: "{{context:input.region}}" } } },
      { key: "new-2", name: "Fetch", kind: "action",
        kindConfig: { target: "http_request", method: "GET", maxBytes: 2048, timeoutSeconds: 10, outputName: "response.json", effect: "read",
                      secretId: secret.id, secretHeader: "X-Api-Key", secretPrefix: "Bearer ",
                      arguments: { url: "https://api.example.com/items", headers: { Accept: "application/json" } } } }
    ])

    assert_response :success
    assert_equal [ "region", "text" ], stored_step("Shape").kind_config.values_at("expression", "output_format")
    assert_equal [ 2048, secret.id, "X-Api-Key", "Bearer " ],
                 stored_step("Fetch").kind_config.values_at("max_bytes", "secret_id", "secret_header", "secret_prefix")
  end

  test "an image block step from the editor saves as <port>.png and a stale .json name is refused" do
    enable_company_feature(:workflow_action_steps, @company)
    connector = create(:api_connector, scope: @project, name: "Gemini")
    operation = create(:api_operation, api_connector: connector, name: "generate_image", http_method: "POST", path: "/g", effect: "write",
                                       input_schema: { "type" => "object", "properties" => { "body" => { "type" => "object" } } },
                                       response_files: [ { "data_path" => "a.*.b", "content_types" => %w[image/png] } ])
    manifest = { "kind" => "block", "namespace" => "acme", "slug" => "make-image", "version" => 1, "label" => "Make image",
                 "executor" => "action", "ports" => { "in" => {}, "out" => { "image" => "aixle/file@1" } },
                 "uses" => { "transport" => "rest", "connection" => "Gemini", "operation" => "generate_image" } }
    create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: "make-image", manifest: manifest)
    image = lambda do |name|
      [ { id: @build.id, name: "Build" },
        { key: "new-1", name: "Make image", kind: "action", dependsOnStepIds: [ @build.id ],
          kindConfig: { target: "rest_operation", apiOperationId: operation.id, arguments: {}, effect: "write", outputName: name,
                        block: "acme/make-image@1" },
          outputAssetSpecs: [ { name: name, assetType: "file", required: true } ] } ]
    end

    without_bullet do
      save(steps: image.call("image.json"))
      assert_response :unprocessable_entity
      assert_includes response.body, "output_name must end in .png for an operation that returns an image"
    end

    save(steps: image.call("image.png"))

    assert_response :success
    assert_equal "image.png", stored_step("Make image").kind_config["output_name"]
  end
end
