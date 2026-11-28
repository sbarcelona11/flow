# frozen_string_literal: true

require "test_helper"

module Modules
  class PortTypesModesTest < ActiveSupport::TestCase
    T = PortTypes

    test "a whole JSON argument accepts only what survives JSON parsing" do
      [ [ T::INTEGER, T::NUMBER ], [ T::STRING, T::FILE ], [ T::DATE, T::STRING ], [ T::DATETIME, T::STRING ], [ "aixle/period@1", T::STRING ],
        [ T::STRING, T::STRING ] ].each do |from, to|
        assert T.check(from, to, file: "a.json", json_argument: true).ok, "#{from} -> #{to}"
      end
      assert T.check(T::FILE, T::RECORD, file: "a.json", json_argument: true).ok
    end

    test "a whole JSON argument refuses a number, a record or a json file for text, with a reason" do
      [ [ T::INTEGER, T::STRING ], [ T::NUMBER, T::STRING ], [ "aixle/boolean@1", T::STRING ], [ T::RECORD, T::STRING ], [ T::FILE, T::STRING ] ].each do |from, to|
        verdict = T.check(from, to, file: "a.json", json_argument: true)

        assert_not verdict.ok, "#{from} -> #{to}"
        assert_predicate verdict.reason, :present?
      end
    end

    test "the generic mode keeps its permissive answers" do
      assert T.check(T::INTEGER, T::STRING).ok
      assert T.check(T::RECORD, T::STRING).ok
    end

    test "a literal is accepted for a port when its text parses as the port's type" do
      { T::INTEGER => "12", T::NUMBER => "1.5", "aixle/boolean@1" => "true", T::DATE => "2026-11-28", T::DATETIME => "2026-11-28T09:00:00Z",
        T::STRING => "anything", T::FILE => "anything" }.each do |type, text|
        assert T.check_literal(text, type).ok, "#{text} -> #{type}"
      end
    end

    test "a literal that does not parse is refused with a plain reason" do
      assert_equal "This input takes a whole number: type digits only.", T.check_literal("twelve", T::INTEGER).reason
      assert_not T.check_literal("1.5", T::INTEGER).ok
      assert_not T.check_literal("one", T::NUMBER).ok
      assert_not T.check_literal("yes", "aixle/boolean@1").ok
      assert_not T.check_literal("2026-13-40", T::DATE).ok
      assert_not T.check_literal("tomorrow", T::DATETIME).ok
      assert_not T.check_literal("{}", T::RECORD).ok
    end
  end
end
