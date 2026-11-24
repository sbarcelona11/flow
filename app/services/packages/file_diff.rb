# frozen_string_literal: true

module Packages
  # What changed in a package's files between two versions, as text an administrator can read before approving partner
  # code. Capped so a huge package cannot blow up the page; whatever is cut is counted, never silently dropped.
  module FileDiff
    MAX_FILES = 50
    MAX_LINES = 300
    MAX_COMPARED_LINES = 2000

    Entry = Data.define(:name, :change, :binary, :size, :sha256, :lines, :hidden_lines)
    Result = Data.define(:entries, :hidden_files)

    module_function

    # @param previous [PackageVersion, nil] the version to compare against; nil shows every file as added
    # @param current [PackageVersion]
    def between(previous, current)
      before = previous ? previous.files : {}
      after = current.files
      names = (before.keys | after.keys).sort.select { |name| bytes(before, name) != bytes(after, name) }
      entries = names.first(MAX_FILES).map { |name| entry(name, bytes(before, name), bytes(after, name)) }
      Result.new(entries: entries, hidden_files: [ names.size - MAX_FILES, 0 ].max)
    end

    def bytes(files, name)
      file = files[name]
      file && Base64.strict_decode64(file.fetch("base64"))
    end

    def entry(name, old, new)
      change = old.nil? ? "added" : (new.nil? ? "removed" : "changed")
      shown = new || old
      if binary?(old) || binary?(new)
        return Entry.new(name: name, change: change, binary: true, size: shown.bytesize,
                         sha256: Digest::SHA256.hexdigest(shown), lines: [], hidden_lines: 0)
      end

      lines = line_diff(text_lines(old), text_lines(new))
      Entry.new(name: name, change: change, binary: false, size: shown.bytesize, sha256: nil,
                lines: lines.first(MAX_LINES), hidden_lines: [ lines.size - MAX_LINES, 0 ].max)
    end

    def binary?(content)
      return false if content.nil?

      content.include?("\0") || !content.dup.force_encoding(Encoding::UTF_8).valid_encoding?
    end

    def text_lines(content) = content.nil? ? [] : content.dup.force_encoding(Encoding::UTF_8).lines.map(&:chomp)

    # Rows of `[op, text]` with op "+" or "-", from a longest-common-subsequence walk over the first MAX_COMPARED_LINES
    # lines of each side.
    def line_diff(old, new)
      old = old.first(MAX_COMPARED_LINES)
      new = new.first(MAX_COMPARED_LINES)
      table = Array.new(old.size + 1) { Array.new(new.size + 1, 0) }
      (old.size - 1).downto(0) do |i|
        (new.size - 1).downto(0) do |j|
          table[i][j] = old[i] == new[j] ? table[i + 1][j + 1] + 1 : [ table[i + 1][j], table[i][j + 1] ].max
        end
      end
      rows = []
      i = j = 0
      while i < old.size && j < new.size
        if old[i] == new[j]
          i += 1
          j += 1
        elsif table[i + 1][j] >= table[i][j + 1]
          rows << [ "-", old[i] ]
          i += 1
        else
          rows << [ "+", new[j] ]
          j += 1
        end
      end
      rows.concat(old[i..].map { |line| [ "-", line ] }, new[j..].map { |line| [ "+", line ] })
    end
  end
end
