# frozen_string_literal: true

require "test_helper"

class Workflows::BranchPathsTest < ActiveSupport::TestCase
  Row = Struct.new(:id, :depends_on_step_ids, :branch_dependencies)

  def via(*rows) = Workflows::BranchPaths.static(rows)

  test "a branch edge adds its pair and the pairs travel downstream" do
    paths = via(Row.new(1, [], nil), Row.new(2, [ 1 ], { "1" => "then" }), Row.new(3, [ 2 ], nil), Row.new(4, [ 1 ], nil))

    assert_empty paths[1]
    assert_equal Set[[ 1, "then" ]], paths[2]
    assert_equal Set[[ 1, "then" ]], paths[3]
    assert_empty paths[4]
  end

  test "a step after both branches carries both" do
    paths = via(Row.new(1, [], nil), Row.new(2, [ 1 ], { "1" => "then" }), Row.new(3, [ 1 ], { "1" => "else" }), Row.new(4, [ 2, 3 ], nil))

    assert_equal Set[[ 1, "then" ], [ 1, "else" ]], paths[4]
  end

  test "nested conditions accumulate their pairs" do
    paths = via(Row.new(1, [], nil), Row.new(2, [ 1 ], { "1" => "else" }), Row.new(3, [ 2 ], nil), Row.new(4, [ 3 ], { "3" => "then" }))

    assert_equal Set[[ 1, "else" ], [ 3, "then" ]], paths[4]
  end

  test "keys with leading zeros are ids and a cycle does not hang" do
    assert_equal Set[[ 1, "then" ]], via(Row.new(1, [], nil), Row.new(2, [ 1 ], { "01" => "then" }))[2]
    assert_kind_of Hash, via(Row.new(1, [ 2 ], nil), Row.new(2, [ 1 ], nil))
  end

  test "upstream lists every ancestor" do
    up = Workflows::BranchPaths.upstream([ Row.new(1, [], nil), Row.new(2, [ 1 ], nil), Row.new(3, [ 2 ], nil) ])

    assert_equal Set[1, 2], up[3]
    assert_empty up[1]
  end
end
