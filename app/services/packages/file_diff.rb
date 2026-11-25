# frozen_string_literal: true

module Packages
  # What changed in a package's files between two versions, as text an administrator can read before approving partner
  # code. Work is bounded (a cell budget for the line comparison, a cap on files and lines shown), and every bound that
  # hides something says how much, counted against the real files.
  module FileDiff
    MAX_FILES = 50
    MAX_LISTED_NAMES = 500
    MAX_LINES = 300
    MAX_DEFINITION_LINES = 5_000
    FILE_CELL_BUDGET = 1_000_000
    TOTAL_CELL_BUDGET = 4_000_000

    Entry = Data.define(:name, :change, :kind, :size, :sha256, :lines, :hidden_lines, :note)
    Result = Data.define(:entries, :hidden_files, :hidden_names)
    Counts = Data.define(:added, :changed, :removed)

    class Budget
      attr_reader :remaining

      def initialize(cells) = @remaining = cells

      def spend(cells) = @remaining -= cells
    end

    module_function

    # File counts from the stored per-file hashes, without decoding anything.
    def counts(previous, current)
      names = differing_names(previous, current)
      before = previous ? previous.files : {}
      after = current.files
      Counts.new(added: names.count { |name| !before.key?(name) }, removed: names.count { |name| !after.key?(name) },
                 changed: names.count { |name| before.key?(name) && after.key?(name) })
    end

    # @param previous [PackageVersion, nil] nil shows every file as added
    # @param pinned [Array<String>] file names always shown in full, ahead of the cap (files the definition points at)
    def between(previous, current, budget: Budget.new(TOTAL_CELL_BUDGET), pinned: [])
      before = previous ? previous.files : {}
      after = current.files
      names = differing_names(previous, current)
      shown_pinned = (names & pinned).first(MAX_FILES)
      names = shown_pinned + (names - shown_pinned)
      entries = names.first(MAX_FILES).map { |name| entry(name, before[name], after[name], budget) }
      Result.new(entries: entries, hidden_files: [ names.size - MAX_FILES, 0 ].max, hidden_names: names.drop(MAX_FILES).first(MAX_LISTED_NAMES))
    end

    # The definition is not among the stored files, so it is diffed as a pseudo-file `template.yaml`: pretty-printed with
    # sorted keys, through the same trimming and notices as any other file but a far larger line cap: the sections an
    # administrator must see (mcp_servers, tools, triggers) sort after the ones a partner can pad.
    # @param previous [PackageVersion, nil] nil shows the whole definition as added
    def definition_between(previous, current, budget: Budget.new(TOTAL_CELL_BUDGET))
      entry(Templates::Package::DEFINITION_FILE, definition_file(previous), definition_file(current), budget, max_lines: MAX_DEFINITION_LINES)
    end

    def definition_file(version)
      return unless version

      text = YAML.dump(sorted(version.definition))
      { "base64" => Base64.strict_encode64(text), "sha256" => Digest::SHA256.hexdigest(text), "size" => text.bytesize }
    end

    def sorted(value)
      case value
      when Hash then value.sort_by { |key, _| key.to_s }.to_h { |key, child| [ key, sorted(child) ] }
      when Array then value.map { |child| sorted(child) }
      else value
      end
    end

    def differing_names(previous, current)
      before = previous ? previous.files : {}
      after = current.files
      (before.keys | after.keys).sort.select { |name| fingerprint(before[name]) != fingerprint(after[name]) }
    end

    def fingerprint(file) = file && (file["sha256"] || file["base64"])

    def entry(name, old_file, new_file, budget, max_lines: MAX_LINES)
      change = old_file.nil? ? "added" : (new_file.nil? ? "removed" : "changed")
      shown = new_file || old_file
      old = decode(old_file)
      new = decode(new_file)
      return plain(name, change, :unreadable, shown, "unreadable file (stored content is not valid base64)") if old == :bad || new == :bad
      return plain(name, change, :binary, shown, nil, (new || old)) if binary?(old) || binary?(new)

      text_entry(name, change, old, new, budget, max_lines)
    end

    def plain(name, change, kind, stored, note, bytes = nil)
      size = bytes ? bytes.bytesize : stored["size"]
      sha = bytes ? Digest::SHA256.hexdigest(bytes) : stored["sha256"]
      Entry.new(name: name, change: change, kind: kind, size: size, sha256: sha, lines: [], hidden_lines: 0, note: note)
    end

    def decode(file)
      file && Base64.strict_decode64(file.fetch("base64"))
    rescue ArgumentError, KeyError
      :bad
    end

    def binary?(content)
      return false if content.nil?

      content.include?("\0") || !content.dup.force_encoding(Encoding::UTF_8).valid_encoding?
    end

    def text_lines(content) = content.nil? ? [] : content.dup.force_encoding(Encoding::UTF_8).lines

    def text_entry(name, change, old, new, budget, max_lines)
      old_lines = text_lines(old)
      new_lines = text_lines(new)
      prefix = common_prefix(old_lines, new_lines)
      suffix = common_suffix(old_lines, new_lines, prefix)
      old_mid = old_lines[prefix...(old_lines.size - suffix)]
      new_mid = new_lines[prefix...(new_lines.size - suffix)]
      cells = old_mid.size * new_mid.size
      size = (new || old).bytesize
      sha = Digest::SHA256.hexdigest(new || old)

      if cells > FILE_CELL_BUDGET
        return too_large(name, change, [ old, new ], [ old_lines, new_lines ], [ old_mid, new_mid ], max_lines)
      elsif cells > budget.remaining
        note = "not compared (comparison budget used up): #{old_lines.size} lines before, #{new_lines.size} lines after"
        return Entry.new(name: name, change: change, kind: :not_compared, size: size, sha256: sha, lines: [], hidden_lines: 0, note: note)
      end

      budget.spend(cells)
      rows = line_diff(old_mid, new_mid).map { |op, line| [ op, display(line) ] }
      Entry.new(name: name, change: change, kind: :text, size: size, sha256: sha, lines: rows.first(max_lines),
                hidden_lines: [ rows.size - max_lines, 0 ].max, note: nil)
    end

    def too_large(name, change, (old, new), (old_lines, new_lines), (old_mid, new_mid), max_lines)
      old_shown = old_mid.first(max_lines / 2)
      new_shown = new_mid.first(max_lines - old_shown.size)
      rows = old_shown.map { |line| [ "-", display(line) ] } + new_shown.map { |line| [ "+", display(line) ] }
      note = "file too large to diff line by line: old #{old_lines.size} lines / sha256 #{old ? Digest::SHA256.hexdigest(old) : 'none'}, " \
             "new #{new_lines.size} lines / sha256 #{new ? Digest::SHA256.hexdigest(new) : 'none'}, " \
             "#{old_mid.size + new_mid.size} lines differ in the middle"
      Entry.new(name: name, change: change, kind: :too_large, size: (new || old).bytesize, sha256: Digest::SHA256.hexdigest(new || old),
                lines: rows, hidden_lines: old_mid.size + new_mid.size - rows.size, note: note)
    end

    # Line endings are kept in the comparison, so a CRLF-only change is a change; display makes them visible, with the other control characters.
    def display(line)
      text = VisibleChars.call(line.delete_suffix("\n").gsub("\r", "\\r"))
      line.end_with?("\n") ? text : "#{text} [no newline at end of file]"
    end

    def common_prefix(old, new)
      limit = [ old.size, new.size ].min
      index = 0
      index += 1 while index < limit && old[index] == new[index]
      index
    end

    def common_suffix(old, new, prefix)
      limit = [ old.size, new.size ].min - prefix
      count = 0
      count += 1 while count < limit && old[old.size - 1 - count] == new[new.size - 1 - count]
      count
    end

    def line_diff(old, new)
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
