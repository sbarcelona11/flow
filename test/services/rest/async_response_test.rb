# frozen_string_literal: true

require "test_helper"

class Rest::AsyncResponseTest < ActiveSupport::TestCase
  CONFIG = {
    "handle" => { "body_path" => "data.0.id" },
    "status" => { "path" => "/jobs/{handle}", "state_path" => "job.state", "done_values" => [ "ok", 2 ],
                  "failed_values" => [ "bad" ], "error_path" => "job.error" },
    "result" => { "result_path" => "job.output", "cost_path" => "job.units", "cost_multiplier" => 4 },
    "deadline_seconds" => 600
  }.freeze

  setup { @connector = build(:api_connector, base_url: "https://api.example.com/v1") }

  def answer(structured: nil, status: 200, ok: true, headers: {}, error: nil)
    Rest::OperationCaller::Result.new(ok: ok, structured: structured, status: status, error: error, headers: headers,
                                      redactor: ->(text) { text.gsub("SECRET", "[redacted]") })
  end

  test "dig walks hashes and numeric array segments and answers nil for anything missing" do
    value = { "a" => { "b" => [ { "c" => 1 } ] } }

    assert_equal 1, Rest::AsyncResponse.dig(value, "a.b.0.c")
    assert_nil Rest::AsyncResponse.dig(value, "a.b.x")
    assert_nil Rest::AsyncResponse.dig(value, "a.z.y")
    assert_nil Rest::AsyncResponse.dig("text", "a")
  end

  test "handle reads the body path, stringifies an integer and refuses unsafe text" do
    assert_equal "j-1", Rest::AsyncResponse.handle(answer(structured: { "data" => [ { "id" => "j-1" } ] }), CONFIG, @connector)
    assert_equal "7", Rest::AsyncResponse.handle(answer(structured: { "data" => [ { "id" => 7 } ] }), CONFIG, @connector)
    [ "a/b", "../x", "..", "a?b", "a#b", "a b", "", "x" * 201 ].each do |bad|
      assert_nil Rest::AsyncResponse.handle(answer(structured: { "data" => [ { "id" => bad } ] }), CONFIG, @connector), bad
    end
    assert_nil Rest::AsyncResponse.handle(answer(ok: false, status: 500), CONFIG, @connector)
  end

  test "handle from a header" do
    config = CONFIG.merge("handle" => { "header" => "X-Job" })

    assert_equal "abc", Rest::AsyncResponse.handle(answer(headers: { "x-job" => "abc" }), config, @connector)
    assert_equal "9", Rest::AsyncResponse.handle(answer(headers: { "x-job" => "https://API.example.com/v1/jobs/9/" }), config, @connector)
    assert_equal "9", Rest::AsyncResponse.handle(answer(headers: { "x-job" => "/v1/jobs/9" }), config, @connector)
    assert_nil Rest::AsyncResponse.handle(answer(headers: { "x-job" => "http://api.example.com/v1/jobs/9" }), config, @connector)
    assert_nil Rest::AsyncResponse.handle(answer(headers: { "x-job" => "https://evil.example/jobs/9" }), config, @connector)
    assert_nil Rest::AsyncResponse.handle(answer(headers: { "x-job" => "mailto:a/b" }), config, @connector)
    assert_nil Rest::AsyncResponse.handle(answer(headers: {}), config, @connector)
  end

  test "job_status maps the state, the inline result and the cost" do
    running = Rest::AsyncResponse.job_status(answer(structured: { "job" => { "state" => "queued" } }), CONFIG)
    done = Rest::AsyncResponse.job_status(answer(structured: { "job" => { "state" => 2, "output" => { "x" => 1 }, "units" => 2.5 } }), CONFIG)
    failed = Rest::AsyncResponse.job_status(answer(structured: { "job" => { "state" => "bad", "error" => "no SECRET" } }), CONFIG)

    assert_equal [ "running", false ], [ running.state, running.transient ]
    assert_equal [ "done", { "x" => 1 }, 10 ], [ done.state, done.result, done.reported_cost_cents ]
    assert_equal [ "failed", "no [redacted]" ], [ failed.state, failed.error ]
  end

  test "job_status ignores a negative or non-numeric cost" do
    [ -1, "abc", nil, [ 1 ] ].each do |units|
      status = Rest::AsyncResponse.job_status(answer(structured: { "job" => { "state" => "ok", "units" => units } }), CONFIG)

      assert_nil status.reported_cost_cents, units.inspect
    end
  end

  test "job_status classifies HTTP failures" do
    { 408 => true, 425 => true, 429 => true, 500 => true, 503 => true, nil => true, 400 => false, 404 => false, 302 => false }.each do |code, transient|
      status = Rest::AsyncResponse.job_status(answer(ok: false, status: code, error: "x"), CONFIG)

      assert_equal [ transient ? "running" : "failed", transient ], [ status.state, status.transient ], code.inspect
    end
  end

  test "job_status treats a 200 without a readable state as transient" do
    [ answer(structured: nil), answer(structured: { "job" => {} }), answer(structured: { "job" => { "state" => { "a" => 1 } } }) ].each do |result|
      status = Rest::AsyncResponse.job_status(result, CONFIG)

      assert_equal [ "running", true ], [ status.state, status.transient ]
    end
  end
end
