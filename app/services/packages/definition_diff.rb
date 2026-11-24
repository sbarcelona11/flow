# frozen_string_literal: true

module Packages
  # A compact diff between two package versions' definitions, as plain rows for an admin to read. Not the
  # upgrade plan (that one needs an installed project to compare against).
  module DefinitionDiff
    Row = Data.define(:change, :path, :before, :after)

    module_function

    def between(previous, current)
      before = flatten(previous.definition)
      after = flatten(current.definition)
      (before.keys | after.keys).sort.filter_map do |path|
        next if before[path] == after[path]

        Row.new(change: change_of(before, after, path), path: path, before: before[path], after: after[path])
      end
    end

    def change_of(before, after, path)
      return "added" unless before.key?(path)

      after.key?(path) ? "changed" : "removed"
    end

    def flatten(value, prefix = nil, into = {})
      case value
      when Hash then value.each { |key, child| flatten(child, [ prefix, key ].compact.join("."), into) }
      when Array then value.each_with_index { |child, index| flatten(child, "#{prefix}[#{index}]", into) }
      else into[prefix.to_s] = value
      end
      into
    end
  end
end
