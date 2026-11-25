# frozen_string_literal: true

require "test_helper"

class Packages::FileDiffTest < ActiveSupport::TestCase
  def version(files)
    serialized = files.transform_values { |bytes| { "base64" => Base64.strict_encode64(bytes) } }
    PackageVersion.new(files: serialized)
  end

  test "a changed file gives the removed and added lines only" do
    result = Packages::FileDiff.between(version("a.txt" => "one\ntwo\nthree\n", "same.txt" => "x"),
                                        version("a.txt" => "one\n2\nthree\n", "same.txt" => "x"))

    assert_equal 1, result.entries.size
    assert_equal [ [ "-", "two" ], [ "+", "2" ] ], result.entries.first.lines
    assert_equal "changed", result.entries.first.change
  end

  test "a new file is all additions and a first version shows every file" do
    result = Packages::FileDiff.between(nil, version("a.txt" => "x\ny\n", "b.txt" => "z"))

    assert_equal %w[a.txt b.txt], result.entries.map(&:name)
    assert_equal [ [ "+", "x" ], [ "+", "y" ] ], result.entries.first.lines
    assert_equal "added", result.entries.first.change
  end

  test "a bidi override in a file line is shown as a marker, not applied" do
    result = Packages::FileDiff.between(nil, version("a.txt" => "if (admin) {\u202E // x\n"))

    assert_equal [ [ "+", "if (admin) {\\u{202E} // x" ] ], result.entries.first.lines
  end

  test "a bidi override in the definition is shown as a marker" do
    current = PackageVersion.new(definition: { "name" => "Pay\u202Ement" })

    entry = Packages::FileDiff.definition_between(nil, current)

    assert(entry.lines.any? { |_, text| text.include?("Pay\\u{202E}ment") })
    assert_equal "template.yaml", entry.name
  end

  test "a binary file is summarised, never decoded" do
    bytes = "\x00\x01\xFF".b
    result = Packages::FileDiff.between(nil, version("logo.png" => bytes))

    entry = result.entries.first
    assert_equal :binary, entry.kind
    assert_equal [ 3, Digest::SHA256.hexdigest(bytes), [] ], [ entry.size, entry.sha256, entry.lines ]
  end

  test "files and lines are capped and the rest is counted" do
    many = (1..55).to_h { |n| [ "f#{format('%02d', n)}.txt", "x" ] }
    result = Packages::FileDiff.between(nil, version(many))
    assert_equal [ 50, 5 ], [ result.entries.size, result.hidden_files ]

    long = Packages::FileDiff.between(nil, version("long.txt" => (1..350).map { |n| "line #{n}\n" }.join))
    assert_equal [ 300, 50 ], [ long.entries.first.lines.size, long.entries.first.hidden_lines ]
  end

  def lines(count, from: 1) = (from...(from + count)).map { |n| "line #{n}\n" }.join

  test "a change after line 2000 is shown, with the prefix and suffix trimmed" do
    old = lines(5000)
    new = old.sub("line 3000\n", "evil 3000\n")
    entry = Packages::FileDiff.between(version("big.rb" => old), version("big.rb" => new)).entries.first

    assert_equal :text, entry.kind
    assert_equal [ [ "-", "line 3000" ], [ "+", "evil 3000" ] ], entry.lines
    assert_equal 0, entry.hidden_lines
  end

  test "a huge differing middle is flagged, never silently cut, and hidden counts are real" do
    old = lines(2000)
    new = lines(2000, from: 5000)
    entry = Packages::FileDiff.between(version("big.rb" => old), version("big.rb" => new)).entries.first

    assert_equal :too_large, entry.kind
    assert_match(/too large to diff line by line: old 2000 lines \/ sha256 #{Digest::SHA256.hexdigest(old)}, new 2000 lines/, entry.note)
    assert_match(/4000 lines differ in the middle/, entry.note)
    assert_equal 300, entry.lines.size
    assert_equal 3700, entry.hidden_lines
    assert_equal [ "-", "+" ], entry.lines.map(&:first).uniq
  end

  test "an added file longer than the cap counts the real hidden lines" do
    entry = Packages::FileDiff.between(nil, version("a.txt" => lines(1000))).entries.first

    assert_equal [ 300, 700 ], [ entry.lines.size, entry.hidden_lines ]
  end

  test "a line-ending-only change is a change and shows the endings" do
    entry = Packages::FileDiff.between(version("a.txt" => "one\ntwo\n"), version("a.txt" => "one\r\ntwo\n")).entries.first

    assert_equal [ [ "-", "one" ], [ "+", "one\\r" ] ], entry.lines
  end

  test "the comparison budget is shared and a file past it is listed as not compared" do
    before = { "a.txt" => "1\n2\n3\n", "b.txt" => "1\n2\n3\n" }
    after = { "a.txt" => "x\ny\nz\n", "b.txt" => "x\ny\nz\n" }
    entries = Packages::FileDiff.between(version(before), version(after), budget: Packages::FileDiff::Budget.new(10)).entries

    assert_equal %i[text not_compared], entries.map(&:kind)
    assert_equal 6, entries.last.size
    assert_match(/budget/, entries.last.note)
  end

  test "a malformed stored file is reported, not raised" do
    broken = PackageVersion.new(files: { "x.txt" => { "base64" => "!!!", "sha256" => "abc", "size" => 3 } })
    entry = Packages::FileDiff.between(nil, broken).entries.first

    assert_equal [ :unreadable, "abc" ], [ entry.kind, entry.sha256 ]
  end

  test "counts come from the stored hashes without decoding" do
    before = PackageVersion.new(files: { "a" => { "base64" => "!!!", "sha256" => "1" }, "b" => { "base64" => "!!!", "sha256" => "2" },
                                         "gone" => { "base64" => "!!!", "sha256" => "3" } })
    after = PackageVersion.new(files: { "a" => { "base64" => "!!!", "sha256" => "1" }, "b" => { "base64" => "!!!", "sha256" => "9" },
                                        "new" => { "base64" => "!!!", "sha256" => "4" } })

    counts = Packages::FileDiff.counts(before, after)

    assert_equal [ 1, 1, 1 ], [ counts.added, counts.changed, counts.removed ]
  end

  test "more pinned files than the cap still count every hidden file" do
    pinned = (1..60).map { |i| format("pin%02d.json", i) }
    files = (pinned + %w[a.txt b.txt c.txt]).index_with { "x" }

    result = Packages::FileDiff.between(nil, version(files), pinned: pinned)

    assert_equal [ 50, 13 ], [ result.entries.size, result.hidden_files ]
    assert(result.entries.all? { |entry| pinned.include?(entry.name) })
  end
end
