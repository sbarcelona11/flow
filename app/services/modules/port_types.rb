# frozen_string_literal: true

module Modules
  # The one rule for whether an output of one type can feed an input of another. The canvas asks it through the
  # port-check endpoint and never decides on its own.
  module PortTypes
    Verdict = Data.define(:ok, :reason, :note)

    FILE = "aixle/file@1"
    STRING = "aixle/string@1"
    RECORD = "aixle/record@1"
    NUMBER = "aixle/number@1"
    INTEGER = "aixle/integer@1"
    BOOLEAN = "aixle/boolean@1"
    DATE = "aixle/date@1"
    DATETIME = "aixle/datetime@1"
    TEXT_EXTENSIONS = %w[.md .txt .json].freeze
    JSON_EXTENSION = ".json"
    TEXT_SCALARS = [ DATE, DATETIME, INTEGER, NUMBER, "aixle/boolean@1", "aixle/period@1" ].freeze
    FRIENDLY = {
      STRING => %w[text texts], RECORD => %w[record records], FILE => %w[file files],
      INTEGER => [ "whole number", "whole numbers" ], NUMBER => %w[number numbers],
      DATE => %w[date dates], DATETIME => [ "date and time", "dates and times" ],
      "aixle/boolean@1" => [ "yes/no value", "yes/no values" ], "aixle/period@1" => %w[period periods]
    }.freeze
    JSON_SCALARS_AS_TEXT = [ DATE, DATETIME, "aixle/period@1" ].freeze
    MAX_ECHO = 80

    module_function

    def compatible?(from, to, file: nil) = check(from, to, file: file).ok

    # `json_argument` is a whole `{{output:…}}` action argument: the file is parsed as JSON and handed to the tool as that
    # value, so only what survives parsing is accepted (text substitution into a prompt is more permissive).
    def check(from, to, file: nil, json_argument: false)
      verdict = generic_check(from, to, file: file)
      return verdict unless json_argument && verdict.ok && from && to && from != to

      survives = (JSON_SCALARS_AS_TEXT.include?(from) && to == STRING) || [ [ INTEGER, NUMBER ], [ STRING, FILE ], [ FILE, RECORD ] ].include?([ from, to ])
      survives ? verdict : refuse(json_reason(from, to))
    end

    # The verdict for a pair as a binding is written: `whole_argument` says the input is the whole value of an inner
    # action argument, which makes a `.json` output read as data. The save and the canvas's port check both ask this, so
    # they cannot disagree.
    def check_binding(from, to, file: nil, whole_argument: false)
      check(from, to, file: file, json_argument: whole_argument && file.to_s.downcase.end_with?(JSON_EXTENSION))
    end

    LITERAL_REASONS = {
      INTEGER => "This input takes a whole number: type digits only.",
      NUMBER => "This input takes a number: type digits only, with a dot for decimals.",
      "aixle/boolean@1" => "This input takes a yes/no value: type true or false.",
      DATE => "This input takes a date: type it as YYYY-MM-DD.",
      DATETIME => "This input takes a date and time: type it like 2026-11-28T09:00:00Z."
    }.freeze

    # A typed literal is text the user wrote, so it fits a port when it parses as the port's type.
    def check_literal(text, to)
      return check(STRING, to) unless LITERAL_REASONS.key?(to)

      literal_parses?(text.to_s, to) ? accept : refuse(LITERAL_REASONS.fetch(to))
    end

    def literal_parses?(text, type)
      case type
      when INTEGER then text.match?(/\A-?\d+\z/)
      when NUMBER then text.match?(/\A-?\d+(\.\d+)?\z/)
      when "aixle/boolean@1" then %w[true false].include?(text)
      when DATE then text.match?(/\A\d{4}-\d{2}-\d{2}\z/) && Date.valid_date?(*text.split("-").map(&:to_i))
      else text.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})\z/) && Time.iso8601(text) && true
      end
    rescue ArgumentError
      false
    end

    def json_reason(from, to)
      "This output is read as data when the step runs, so a #{friendly(from)} can't feed this #{friendly(to)} input as it is."
    end

    def generic_check(from, to, file: nil)
      unknown = [ from, to ].compact.find { |ref| !Manifest.type_ref?(ref) }
      return refuse("Unknown type #{echo(unknown)}.") if unknown
      return accept if from.nil? || to.nil? || from == to

      extension = extension_of(file)
      return accept if from == FILE && to == STRING && TEXT_EXTENSIONS.include?(extension)
      return accept("The text is passed as it is.") if from == STRING && to == FILE
      return accept if from == FILE && to == RECORD && extension == JSON_EXTENSION
      return accept("The record is passed as JSON text.") if from == RECORD && to == STRING
      return accept("The value is passed as text.") if TEXT_SCALARS.include?(from) && to == STRING
      return accept if from == INTEGER && to == NUMBER

      refuse(reason_for(from, to))
    end

    def friendly(ref)
      inner = Manifest.unwrap_list(ref)
      names = FRIENDLY[inner]
      return echo(ref) unless names
      inner == ref ? names.first : "list of #{names.last}"
    end

    def echo(ref)
      text = ref.to_s
      text.length > MAX_ECHO ? "#{text[0, MAX_ECHO]}…" : text
    end

    def extension_of(file)
      File.extname(file.to_s).downcase
    rescue ArgumentError
      ""
    end

    def reason_for(from, to)
      if Manifest.unwrap_list(from) == to
        "This output is a #{friendly(from)} and the input takes one. It needs a For each, which is not available yet."
      elsif from.start_with?("list<")
        "This output is a #{friendly(from)}, which a #{friendly(to)} input can't take as a whole. It needs a For each, which is not available yet."
      elsif from == FILE && to == STRING
        "This output is a file that isn't text (.md, .txt or .json), so it can't feed a text input."
      elsif from == RECORD && to == FILE
        "A record can't be saved as a file directly. Pass it as text instead."
      elsif from == DATE && to == DATETIME
        "A date has no time of day, so it can't feed an input that needs a date and time."
      elsif Manifest.unwrap_list(from).sub(/@\d+\z/, "") == Manifest.unwrap_list(to).sub(/@\d+\z/, "")
        "These are different versions of the same type (#{echo(from)} and #{echo(to)}), so they can't be connected."
      else
        "This input takes a #{friendly(to)}, but the output is a #{friendly(from)}."
      end
    end

    def accept(note = nil) = Verdict.new(ok: true, reason: nil, note: note)

    def refuse(reason) = Verdict.new(ok: false, reason: reason, note: nil)
  end
end
