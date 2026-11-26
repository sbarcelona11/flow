# frozen_string_literal: true

require "test_helper"

class Packages::PaginationRulesTest < ActiveSupport::TestCase
  Rules = Packages::PaginationRules

  VALID = {
    "cursor" => { "kind" => "cursor", "cursor_param" => "after", "next_cursor_path" => "meta.next", "items_path" => "data" },
    "page" => { "kind" => "page", "page_param" => "page", "start_page" => 0, "size_param" => "per_page", "size" => 100, "max_pages" => 20 },
    "offset" => { "kind" => "offset", "offset_param" => "offset", "limit_param" => "limit", "limit" => 200 },
    "link_header" => { "kind" => "link_header" }
  }.freeze

  def errors_for(config, effect: "read", async: false) = Rules.errors(config, effect: effect, async: async)

  test "one valid example per kind" do
    VALID.each { |kind, config| assert_empty errors_for(config), kind }
  end

  test "max_pages defaults to 10 and is read from the config" do
    assert_equal 10, Rules.max_pages(VALID["cursor"])
    assert_equal 20, Rules.max_pages(VALID["page"])
    assert_equal 10, Rules.max_pages(nil)
  end

  test "max_pages over 50 is refused" do
    assert_predicate errors_for(VALID["cursor"].merge("max_pages" => 51)), :any?
    assert_predicate errors_for(VALID["cursor"].merge("max_pages" => 0)), :any?
    assert_empty errors_for(VALID["cursor"].merge("max_pages" => 50))
  end

  test "a write can't paginate" do
    assert_includes errors_for(VALID["cursor"], effect: "write"), "only read operations can paginate"
    assert_includes errors_for(VALID["link_header"], effect: "send"), "only read operations can paginate"
  end

  test "an async operation can't paginate" do
    assert_includes errors_for(VALID["cursor"], async: true), "an asynchronous operation can't paginate"
  end

  test "size without size_param is refused, and the other way round" do
    assert_predicate errors_for({ "kind" => "page", "page_param" => "page", "size" => 50 }), :any?
    assert_predicate errors_for({ "kind" => "page", "page_param" => "page", "size_param" => "n" }), :any?
  end

  test "a required key of the kind is refused when missing" do
    assert_predicate errors_for({ "kind" => "cursor", "cursor_param" => "after" }), :any?
    assert_predicate errors_for({ "kind" => "offset", "offset_param" => "offset", "limit" => 10 }), :any?
    assert_predicate errors_for({ "kind" => "page" }), :any?
    assert_predicate errors_for({ "items_path" => "data" }), :any?
  end

  test "an unknown key is refused, including one that belongs to another kind" do
    assert_predicate errors_for(VALID["link_header"].merge("surprise" => 1)), :any?
    assert_predicate errors_for(VALID["link_header"].merge("cursor_param" => "after")), :any?
    assert_predicate errors_for(VALID["cursor"].merge("kind" => "random")), :any?
  end

  test "a parameter name with a space is refused" do
    assert_predicate errors_for(VALID["cursor"].merge("cursor_param" => "after cursor")), :any?
    assert_predicate errors_for(VALID["page"].merge("size_param" => "per page")), :any?
  end

  test "start_page is 0 or 1, and the size and limit stay within 1..1000" do
    assert_predicate errors_for(VALID["page"].merge("start_page" => 2)), :any?
    assert_predicate errors_for(VALID["page"].merge("size" => 1001)), :any?
    assert_predicate errors_for(VALID["offset"].merge("limit" => 0)), :any?
  end

  test "an items_path must be a dot path, and the config must be an object" do
    assert_predicate errors_for(VALID["cursor"].merge("items_path" => "data..x")), :any?
    assert_equal [ "must be an object" ], errors_for("cursor")
  end
end
