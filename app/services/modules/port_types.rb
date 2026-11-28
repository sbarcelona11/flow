module Modules
  # The one rule for whether an output of one type can feed an input of another. The canvas asks it through the
  # port-check endpoint and never decides on its own.
  module PortTypes
    Verdict = Data.define(:ok, :reason, :note)

    FILE = "aixle/file@1".freeze
    STRING = "aixle/string@1".freeze
    RECORD = "aixle/record@1".freeze
    TEXT_EXTENSIONS = %w[.md .txt].freeze
    JSON_EXTENSION = ".json".freeze
    SCALARS = %w[date datetime integer number boolean period].map { |name| "aixle/#{name}@1" }.freeze

    module_function

    def compatible?(from, to, file: nil) = check(from, to, file: file).ok

    def check(from, to, file: nil)
      return accept if from.nil? || to.nil? || from == to

      extension = File.extname(file.to_s).downcase
      return accept if from == FILE && to == STRING && TEXT_EXTENSIONS.include?(extension)
      return accept("The text is passed as it is.") if from == STRING && to == FILE
      return accept if from == FILE && to == RECORD && extension == JSON_EXTENSION
      return accept("The record is passed as JSON text.") if from == RECORD && to == STRING
      return accept("The value is passed as text.") if SCALARS.include?(from) && to == STRING

      if Manifest.unwrap_list(from) == to && from != to
        return refuse("This output is a list of #{to} and the input takes one. It needs a For each, which is not available yet.")
      end
      if from == FILE && to == STRING
        return refuse("This output is a file that isn't text (.md or .txt), so it can't feed a text input.")
      end

      refuse("This input takes #{to}, but the output is #{from}.")
    end

    def accept(note = nil) = Verdict.new(ok: true, reason: nil, note: note)

    def refuse(reason) = Verdict.new(ok: false, reason: reason, note: nil)
  end
end
