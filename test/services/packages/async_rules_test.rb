# frozen_string_literal: true

require "test_helper"

class Packages::AsyncRulesTest < ActiveSupport::TestCase
  Rules = Packages::AsyncRules

  VALID = { "handle" => { "body_path" => "id" },
            "status" => { "path" => "/jobs/{handle}", "state_path" => "status", "done_values" => [ "succeeded" ], "failed_values" => [ "failed" ] },
            "result" => { "result_url_path" => "output.url", "content_types" => [ "image/png" ] },
            "result_hosts" => [ "files.acme-cdn.com" ], "deadline_seconds" => 900 }.freeze

  def errors_for(change) = Rules.errors(VALID.deep_merge(change), http_method: "POST")

  test "a complete section is valid" do
    assert_empty Rules.errors(VALID, http_method: "POST")
  end

  test "refuses what would send the poll or the download somewhere unsafe" do
    assert_includes errors_for("status" => { "path" => "/jobs/{handle}/{other}" }).join, "{handle}"
    assert_includes errors_for("status" => { "path" => "https://evil.example/jobs" }).join, "path"
    assert_includes errors_for("result_hosts" => [ "10.0.0.1" ]).join, "IP address"
    assert_includes errors_for("result_hosts" => [ "cdn.internal" ]).join, "internal"
    assert_includes errors_for("result" => { "max_bytes" => 600.megabytes }).join, "500 MB"
    assert_includes errors_for("deadline_seconds" => 90_000).join, "86400"
    assert_includes errors_for("status" => { "done_values" => [ "x" ], "failed_values" => [ "x" ] }).join, "both"
    assert_includes errors_for("idempotency_header" => "Authorization").join, "credential"
  end

  test "a status path with no {handle} is refused" do
    assert_includes errors_for("status" => { "path" => "/jobs" }).join, "{handle}"
  end

  test "the handle is read from exactly one place, and a header name must be valid" do
    assert_predicate Rules.errors(VALID.merge("handle" => {}), http_method: "POST"), :any?
    assert_predicate Rules.errors(VALID.merge("handle" => { "body_path" => "id", "header" => "Location" }), http_method: "POST"), :any?
    assert_empty Rules.errors(VALID.merge("handle" => { "header" => "Location" }), http_method: "POST")
    assert_predicate Rules.errors(VALID.merge("handle" => { "header" => "Bad Header" }), http_method: "POST"), :any?
  end

  test "the result is read from exactly one place; a URL needs content types of type/subtype" do
    assert_predicate Rules.errors(VALID.merge("result" => { "content_types" => [ "image/png" ] }), http_method: "POST"), :any?
    both = { "result_path" => "a", "result_url_path" => "b", "content_types" => [ "image/png" ] }
    assert_predicate Rules.errors(VALID.merge("result" => both), http_method: "POST"), :any?
    assert_predicate errors_for("result" => { "content_types" => [ "image" ] }), :any?
    assert_empty Rules.errors(VALID.merge("result" => { "result_path" => "output.text" }), http_method: "POST")
    assert_predicate Rules.errors(VALID.merge("result" => { "result_url_path" => "output.url" }), http_method: "POST"), :any?
  end

  test "paths are short dot paths of plain segments" do
    [ "a..b", ".a", "a b", "a/b", "a.b.c.d.e.f.g.h.i", "x" * 65, "" ].each do |path|
      assert_predicate errors_for("status" => { "state_path" => path }), :any?, path.inspect
    end
    assert_empty errors_for("result" => { "result_url_path" => "data.0.url" })
  end

  test "the optional numbers are bounded" do
    assert_predicate errors_for("deadline_seconds" => 59), :any?
    assert_predicate errors_for("deadline_seconds" => "900"), :any?
    assert_predicate errors_for("poll_hint_seconds" => 0), :any?
    assert_predicate errors_for("poll_hint_seconds" => 3601), :any?
    assert_empty errors_for("poll_hint_seconds" => 30)
    assert_predicate errors_for("result" => { "cost_multiplier" => 0 }), :any?
    assert_predicate errors_for("result" => { "cost_multiplier" => 10_001 }), :any?
    assert_empty errors_for("result" => { "cost_multiplier" => 5, "cost_path" => "usage.units", "max_bytes" => 500.megabytes })
  end

  test "result hosts are capped at ten and each is a public DNS name" do
    hosts = Array.new(11) { |index| "cdn#{index}.example.com" }
    assert_includes errors_for("result_hosts" => hosts).join, "10"
    assert_empty Rules.errors(VALID.except("result_hosts"), http_method: "POST")
  end

  test "value lists are bounded strings" do
    assert_predicate errors_for("status" => { "done_values" => [] }), :any?
    assert_predicate errors_for("status" => { "done_values" => Array.new(21) { |index| "v#{index}" } }), :any?
    assert_predicate errors_for("status" => { "done_values" => [ "x" * 65 ] }), :any?
  end

  test "the idempotency header can't be a credential, transport or framing header" do
    [ "Authorization", "X-Api-Key", "Host", "Content-Type", "Bad Header" ].each do |name|
      assert_predicate errors_for("idempotency_header" => name), :any?, name
    end
    assert_empty errors_for("idempotency_header" => "Idempotency-Key")
  end

  test "an unknown key, or a section that is not an object, is refused" do
    assert_predicate errors_for("surprise" => 1), :any?
    assert_predicate Rules.errors("nope", http_method: "POST"), :any?
    assert_predicate Rules.errors(VALID.except("status"), http_method: "POST"), :any?
  end

  test "readers give the declared value or the default, with hosts downcased" do
    assert_equal 100.megabytes, Rules.media_max_bytes(VALID)
    assert_equal 5.megabytes, Rules.media_max_bytes(VALID.deep_merge("result" => { "max_bytes" => 5.megabytes }))
    [ nil, "abc", -1, 0 ].each { |bad| assert_equal 100.megabytes, Rules.media_max_bytes(VALID.deep_merge("result" => { "max_bytes" => bad })), bad.inspect }
    assert_equal 500.megabytes, Rules.media_max_bytes(VALID.deep_merge("result" => { "max_bytes" => 10**15 }))
    assert_equal 900, Rules.deadline_seconds(VALID)
    assert_equal [ "files.acme-cdn.com" ], Rules.result_hosts(VALID.merge("result_hosts" => [ "Files.Acme-CDN.com" ]))
    assert_empty Rules.result_hosts(nil)
    assert_nil Rules.deadline_seconds({ "handle" => {} })
  end
end
