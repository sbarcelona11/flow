# frozen_string_literal: true

require "test_helper"

class StepHttpRequestTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @project = create(:project, company: @company, owner: create(:user, company: @company))
    @workflow = create(:workflow, scope: @project)
    @secret = create(:config_item, scope: @project, name: "API_KEY", item_type: :secret, value: "sk-live-1234567890")
  end

  def request_step(**config)
    kind_config = { "target" => "http_request", "arguments" => { "url" => "https://api.example.com/v1/items" } }.merge(config.stringify_keys)
    Step.new(workflow: @workflow, name: "Fetch", kind: "action", agent: nil, kind_config: kind_config)
  end

  def save(step) = with_feature(:workflow_action_steps, true, company: @company) { step.save! }

  def messages(step)
    with_feature(:workflow_action_steps, true, company: @company) { step.valid? }
    step.errors[:kind_config] + step.errors[:base]
  end

  test "a request is read and takes its defaults" do
    step = request_step(effect: "write")
    save(step)

    assert_equal({ "target" => "http_request", "effect" => "read", "method" => "GET", "timeout_seconds" => 30, "max_bytes" => 1_048_576,
                   "output_name" => "response.json", "arguments" => { "url" => "https://api.example.com/v1/items" } }, step.reload.kind_config)
    assert_equal [ { "name" => "response.json" } ], step.output_asset_specs
  end

  test "a secret brings its header default and keeps its prefix" do
    @project.update!(settings: { "http_allowed_hosts" => [ "api.example.com" ] })
    step = request_step(secret_id: @secret.id, secret_prefix: "Bearer ", output_name: "page.txt")
    save(step)

    assert_equal [ "Authorization", "Bearer ", "page.txt" ], step.kind_config.values_at("secret_header", "secret_prefix", "output_name")
  end

  test "normalising a saved request again changes nothing" do
    @project.update!(settings: { "http_allowed_hosts" => [ "api.example.com" ] })
    save(request_step(secret_id: @secret.id, output_name: "page.txt"))
    saved = Step.find_by!(name: "Fetch")

    messages(saved)

    assert_not saved.will_save_change_to_kind_config?
  end

  test "the save refuses what the check refuses" do
    assert_includes messages(request_step(method: "POST")), "Only GET is supported."
    assert_includes messages(request_step(arguments: { "url" => "http://api.example.com/" })), Egress::RequestCheck::URL_MESSAGE
    assert_includes messages(request_step(arguments: { "url" => "https://api.example.com/", "headers" => { "Cookie" => "a" } })),
                    "header Cookie can't be set here; use the secret setting for credentials"
    assert_includes messages(request_step(timeout_seconds: 99)), "timeout_seconds must be an integer between 1 and 60"
  end

  test "a secret needs an allowed host and a secret item" do
    assert_includes messages(request_step(secret_id: @secret.id)),
                    "api.example.com is not on this project's allowed hosts, so a secret can't be sent to it. Add it in Project settings."
    @project.update!(settings: { "http_allowed_hosts" => [ "api.example.com" ] })
    assert_empty messages(request_step(secret_id: @secret.id))
    assert_includes messages(request_step(secret_id: 0)), "The secret must be a secret Config Item of this project."
  end

  test "a request with no secret needs no allow-list" do
    assert_empty messages(request_step)
  end

  test "the arguments must fit the request's schema" do
    assert messages(request_step(arguments: { "url" => "https://api.example.com/", "body" => "x" })).any?
  end

  test "a request can't be saved in a company without the feature" do
    step = request_step

    assert_not step.valid?
    assert_includes step.errors[:kind], "Action steps are not enabled for this company."
  end
end
