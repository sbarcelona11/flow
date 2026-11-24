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

  test "a binary file is summarised, never decoded" do
    bytes = "\x00\x01\xFF".b
    result = Packages::FileDiff.between(nil, version("logo.png" => bytes))

    entry = result.entries.first
    assert entry.binary
    assert_equal [ 3, Digest::SHA256.hexdigest(bytes), [] ], [ entry.size, entry.sha256, entry.lines ]
  end

  test "files and lines are capped and the rest is counted" do
    many = (1..55).to_h { |n| [ "f#{format('%02d', n)}.txt", "x" ] }
    result = Packages::FileDiff.between(nil, version(many))
    assert_equal [ 50, 5 ], [ result.entries.size, result.hidden_files ]

    long = Packages::FileDiff.between(nil, version("long.txt" => (1..350).map { |n| "line #{n}\n" }.join))
    assert_equal [ 300, 50 ], [ long.entries.first.lines.size, long.entries.first.hidden_lines ]
  end
end
