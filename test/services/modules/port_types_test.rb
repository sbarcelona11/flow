# frozen_string_literal: true

require "test_helper"

class Modules::PortTypesTest < ActiveSupport::TestCase
  def check(from, to, file: nil) = Modules::PortTypes.check(from, to, file: file)

  def assert_verdict(verdict, ok:, reason: nil, note: nil)
    assert_equal [ ok, reason, note ], [ verdict.ok, verdict.reason, verdict.note ]
  end

  test "either side untyped is ok" do
    assert_verdict check(nil, "aixle/string@1"), ok: true
    assert_verdict check("aixle/string@1", nil), ok: true
  end

  test "equal types are ok" do
    assert_verdict check("list<aixle/record@1>", "list<aixle/record@1>"), ok: true
  end

  test "a md or txt file feeds a string" do
    assert_verdict check("aixle/file@1", "aixle/string@1", file: "notes.MD"), ok: true
    assert_verdict check("aixle/file@1", "aixle/string@1", file: "a.txt"), ok: true
  end

  test "a string feeds a file with a note" do
    assert_verdict check("aixle/string@1", "aixle/file@1"), ok: true, note: "The text is passed as it is."
  end

  test "a json file feeds a record" do
    assert_verdict check("aixle/file@1", "aixle/record@1", file: "out.json"), ok: true
  end

  test "a record feeds a string as JSON text" do
    assert_verdict check("aixle/record@1", "aixle/string@1"), ok: true, note: "The record is passed as JSON text."
  end

  test "scalars dates and periods feed a string" do
    %w[date datetime integer number boolean period].each do |name|
      assert_verdict check("aixle/#{name}@1", "aixle/string@1"), ok: true, note: "The value is passed as text."
    end
  end

  test "a list does not feed a single value" do
    assert_verdict check("list<aixle/record@1>", "aixle/record@1"), ok: false,
      reason: "This output is a list of records and the input takes one. It needs a For each, which is not available yet."
  end

  test "a file that is not text is refused for a string" do
    assert_verdict check("aixle/file@1", "aixle/string@1", file: "photo.png"), ok: false,
      reason: "This output is a file that isn't text (.md, .txt or .json), so it can't feed a text input."
    assert_verdict check("aixle/file@1", "aixle/string@1"), ok: false,
      reason: "This output is a file that isn't text (.md, .txt or .json), so it can't feed a text input."
  end

  test "anything else is refused" do
    assert_verdict check("aixle/string@1", "aixle/record@1"), ok: false,
      reason: "This input takes a record, but the output is a text."
    assert_verdict check("aixle/file@1", "aixle/record@1", file: "a.md"), ok: false,
      reason: "This input takes a record, but the output is a file."
  end

  test "compatible? answers the verdict's ok" do
    assert Modules::PortTypes.compatible?("aixle/integer@1", "aixle/string@1")
    assert_not Modules::PortTypes.compatible?("aixle/string@1", "aixle/integer@1")
  end

  test "a json file feeds a string because JSON is text" do
    assert_verdict check("aixle/file@1", "aixle/string@1", file: "out.json"), ok: true
  end

  test "a null byte in the file name means no extension and never raises" do
    assert_verdict check("aixle/file@1", "aixle/string@1", file: "a\u0000.md"), ok: false,
      reason: "This output is a file that isn't text (.md, .txt or .json), so it can't feed a text input."
  end

  test "an integer feeds a number" do
    assert_verdict check("aixle/integer@1", "aixle/number@1"), ok: true
  end

  test "a date does not feed a date and time" do
    assert_verdict check("aixle/date@1", "aixle/datetime@1"), ok: false,
      reason: "A date has no time of day, so it can't feed an input that needs a date and time."
  end

  test "a record does not feed a file" do
    assert_verdict check("aixle/record@1", "aixle/file@1"), ok: false,
      reason: "A record can't be saved as a file directly. Pass it as text instead."
  end

  test "a list of numbers does not feed a text input" do
    assert_verdict check("list<aixle/integer@1>", "aixle/string@1"), ok: false,
      reason: "This output is a list of whole numbers, which a text input can't take as a whole. It needs a For each, which is not available yet."
  end

  test "a list of lists is an unknown type" do
    assert_verdict check("list<list<aixle/string@1>>", "aixle/string@1"), ok: false,
      reason: "Unknown type list<list<aixle/string@1>>."
  end

  test "another version is a plain mismatch" do
    assert_verdict check("aixle/record@2", "aixle/record@1"), ok: false,
      reason: "These are different versions of the same type (aixle/record@2 and aixle/record@1), so they can't be connected."
  end

  test "an unknown to is refused even when from is nil" do
    assert_verdict check(nil, "nonsense"), ok: false, reason: "Unknown type nonsense."
    assert_verdict check("nonsense", "nonsense"), ok: false, reason: "Unknown type nonsense."
  end

  test "an unknown type echoes at most 80 characters" do
    reason = check("x" * 300, "aixle/string@1").reason
    assert_equal "Unknown type #{'x' * 80}….", reason
  end
end
