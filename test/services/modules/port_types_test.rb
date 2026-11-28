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
      reason: "This output is a list of aixle/record@1 and the input takes one. It needs a For each, which is not available yet."
  end

  test "a file that is not text is refused for a string" do
    assert_verdict check("aixle/file@1", "aixle/string@1", file: "photo.png"), ok: false,
      reason: "This output is a file that isn't text (.md or .txt), so it can't feed a text input."
    assert_verdict check("aixle/file@1", "aixle/string@1"), ok: false,
      reason: "This output is a file that isn't text (.md or .txt), so it can't feed a text input."
  end

  test "anything else is refused" do
    assert_verdict check("aixle/string@1", "aixle/record@1"), ok: false,
      reason: "This input takes aixle/record@1, but the output is aixle/string@1."
    assert_verdict check("aixle/file@1", "aixle/record@1", file: "a.md"), ok: false,
      reason: "This input takes aixle/record@1, but the output is aixle/file@1."
  end

  test "compatible? answers the verdict's ok" do
    assert Modules::PortTypes.compatible?("aixle/integer@1", "aixle/string@1")
    assert_not Modules::PortTypes.compatible?("aixle/string@1", "aixle/integer@1")
  end
end
