# frozen_string_literal: true

require "test_helper"

module Rest
  class PaginationTest < ActiveSupport::TestCase
    def connector = build(:api_connector, base_url: "https://api.example.com/v1")

    def pagination(**config) = Pagination.new(config.stringify_keys)

    test "cursor reads the next cursor and sends it as the cursor param" do
      pages = pagination(kind: "cursor", cursor_param: "after", next_cursor_path: "meta.next", items_path: "data")
      body = { "data" => [ 1, 2 ], "meta" => { "next" => "c2" } }

      assert_equal({}, pages.first_params)
      assert_equal({ "after" => "c2" }, pages.next_params(body, page: 1, items: [ 1, 2 ]))
      assert_nil pages.next_params({ "data" => [ 3 ], "meta" => { "next" => "" } }, page: 2, items: [ 3 ])
      assert_nil pages.next_params({ "data" => [ 3 ] }, page: 2, items: [ 3 ])
    end

    test "a repeated cursor stops" do
      pages = pagination(kind: "cursor", cursor_param: "after", next_cursor_path: "next")

      assert_equal({ "after" => "a" }, pages.next_params({ "next" => "a" }, page: 1, items: []))
      assert_equal({ "after" => "b" }, pages.next_params({ "next" => "b" }, page: 2, items: []))
      assert_nil pages.next_params({ "next" => "a" }, page: 3, items: [])
    end

    test "a cursor that is not a plain short value stops" do
      pages = pagination(kind: "cursor", cursor_param: "after", next_cursor_path: "next")

      assert_nil pages.next_params({ "next" => { "a" => 1 } }, page: 1, items: [])
      assert_nil pages.next_params({ "next" => "x" * 5000 }, page: 1, items: [])
    end

    test "page sends the page number and size and stops on a short or empty page" do
      pages = pagination(kind: "page", page_param: "page", start_page: 1, size_param: "per_page", size: 2)

      assert_equal({ "page" => "1", "per_page" => "2" }, pages.first_params)
      assert_equal({ "page" => "2", "per_page" => "2" }, pages.next_params({}, page: 1, items: [ 1, 2 ]))
      assert_equal({ "page" => "4", "per_page" => "2" }, pages.next_params({}, page: 3, items: [ 1, 2 ]))
      assert_nil pages.next_params({}, page: 2, items: [ 1 ])
      assert_nil pages.next_params({}, page: 2, items: [])
    end

    test "page without a size stops only on an empty page and honours start_page 0" do
      pages = pagination(kind: "page", page_param: "p", start_page: 0)

      assert_equal({ "p" => "0" }, pages.first_params)
      assert_equal({ "p" => "1" }, pages.next_params({}, page: 1, items: [ 1 ]))
      assert_nil pages.next_params({}, page: 2, items: [])
    end

    test "offset advances by the limit and stops on a short page" do
      pages = pagination(kind: "offset", offset_param: "offset", limit_param: "limit", limit: 3)

      assert_equal({ "offset" => "0", "limit" => "3" }, pages.first_params)
      assert_equal({ "offset" => "3", "limit" => "3" }, pages.next_params({}, page: 1, items: [ 1, 2, 3 ]))
      assert_equal({ "offset" => "6", "limit" => "3" }, pages.next_params({}, page: 2, items: [ 1, 2, 3 ]))
      assert_nil pages.next_params({}, page: 3, items: [ 1, 2 ])
    end

    test "link_header follows rel next" do
      header = '<https://api.example.com/v1/things?page=1>; rel="prev", <https://api.example.com/v1/things?page=3>; rel="next"'

      assert_equal "https://api.example.com/v1/things?page=3", pagination(kind: "link_header").next_uri(header, connector: connector).to_s
      assert_nil pagination(kind: "link_header").next_uri('<https://api.example.com/v1/things?page=1>; rel="prev"', connector: connector)
      assert_nil pagination(kind: "link_header").next_uri(nil, connector: connector)
    end

    test "link_header accepts an unquoted rel and a rel list" do
      pages = pagination(kind: "link_header")

      assert_equal "https://api.example.com/v1/a", pages.next_uri("<https://api.example.com/v1/a>; rel=next", connector: connector).to_s
      assert_equal "https://api.example.com/v1/b", pages.next_uri('<https://api.example.com/v1/b>; rel="next last"', connector: connector).to_s
    end

    test "a Link next on another host is invalid" do
      error = assert_raises(Pagination::Invalid) do
        pagination(kind: "link_header").next_uri('<https://evil.example.net/v1/things?page=2>; rel="next"', connector: connector)
      end

      assert_not_includes error.message, "evil.example.net"
    end

    test "a Link next over http is invalid" do
      assert_raises(Pagination::Invalid) do
        pagination(kind: "link_header").next_uri('<http://api.example.com/v1/things?page=2>; rel="next"', connector: connector)
      end
    end

    test "a Link next with credentials, another port or outside the base path is invalid" do
      pages = pagination(kind: "link_header")

      [ "https://user:pw@api.example.com/v1/a", "https://api.example.com:8443/v1/a", "https://api.example.com/other" ].each do |url|
        assert_raises(Pagination::Invalid, url) { pages.next_uri(%(<#{url}>; rel="next"), connector: connector) }
      end
    end

    test "a path-absolute Link next resolves against the base origin and a relative one is invalid" do
      pages = pagination(kind: "link_header")

      assert_equal "https://api.example.com/v1/a?page=2", pages.next_uri('</v1/a?page=2>; rel="next"', connector: connector).to_s
      assert_raises(Pagination::Invalid) { pages.next_uri('<?page=2>; rel="next"', connector: connector) }
    end

    test "a Link next already requested stops" do
      pages = pagination(kind: "link_header")
      header = '<https://api.example.com/v1/a?page=2>; rel="next"'

      assert pages.next_uri(header, connector: connector)
      assert_nil pages.next_uri(header, connector: connector)
    end

    test "items reads the list at items_path or the root array" do
      assert_equal [ 1 ], pagination(kind: "link_header", items_path: "data.rows").items({ "data" => { "rows" => [ 1 ] } }, page: 1)
      assert_equal [ 1, 2 ], pagination(kind: "link_header").items([ 1, 2 ], page: 1)
    end

    test "items raises when the value is not a list" do
      error = assert_raises(Pagination::Invalid) { pagination(kind: "link_header", items_path: "data").items({ "data" => "x" }, page: 2) }
      assert_equal "page 2: data is not a list", error.message

      assert_raises(Pagination::Invalid) { pagination(kind: "link_header").items({ "a" => 1 }, page: 1) }
    end

    test "combine replaces the array at items_path and keeps the rest of the first body" do
      first = { "data" => [ 1 ], "meta" => { "total" => 9 } }
      combined = pagination(kind: "link_header", items_path: "data").combine(first, [ 1, 2, 3 ])

      assert_equal({ "data" => [ 1, 2, 3 ], "meta" => { "total" => 9 } }, combined)
      assert_equal({ "data" => [ 1 ], "meta" => { "total" => 9 } }, first)
    end

    test "a root array combines to an array" do
      assert_equal [ 1, 2, 3 ], pagination(kind: "link_header").combine([ 1 ], [ 1, 2, 3 ])
    end
  end
end
