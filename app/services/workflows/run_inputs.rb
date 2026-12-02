# frozen_string_literal: true

module Workflows
  # The typed values a person (or an unattended trigger) gives a run. Declared in workflows.config["inputs"], they
  # land in the run's shared_context["input"] and are read as `input.<name>` like any other context key. Not secrets.
  module RunInputs
    TYPES = [ Modules::PortTypes::STRING, Modules::PortTypes::NUMBER, Modules::PortTypes::INTEGER,
              Modules::PortTypes::BOOLEAN, Modules::PortTypes::DATE, Modules::PortTypes::DATETIME,
              Modules::PortTypes::RECORD ].freeze
    MAX = 20
    UNKNOWN_SHOWN = 5
    NAME = /\A[a-z][a-z0-9_]{0,63}\z/
    LABEL_MAX = 100
    DECIMAL = /\A-?\d+(\.\d+)?\z/
    NUMBER_MAX = 10**15
    OFFSET = /(Z|[+-]\d{2}:\d{2})\z/i
    DATE_FORMAT = /\A\d{4}-\d{2}-\d{2}\z/
    RECORD_DEPTH = 5
    RESERVED_KEY = /\A(__|\$)/
    JS_SAFE_INTEGER = (2**53) - 1
    RECORD_PARSE_NESTING = 100
    RECORD_RAW_MAX = Modules::PortBindings::MAX_VALUE_BYTES * 4
    RECORD_HIDDEN_TEXT = /[\u0000\u200B-\u200F\u2028\u2029\u202A-\u202E\u2066-\u2069\uFEFF]/
    RECORD_TEXT_REFUSAL = "must be plain text, without hidden or text-direction characters"
    RECORD_SIZE_REFUSAL = "must be at most 4 KB"
    RECORD_DEPTH_REFUSAL = "must not nest deeper than 5 levels"
    RECORD_DUPLICATE_REFUSAL = "must not repeat a key"
    RECORD_NUMBER_REFUSAL = "numbers above 9007199254740991 are not exact: pass them as text"

    Input = Data.define(:name, :label, :type, :required, :default)
    Result = Data.define(:context, :errors, :missing)

    module_function

    def declared(source)
      config = source.respond_to?(:config) ? source.config : source
      list = config.to_h["inputs"]
      return [] unless list.is_a?(Array)

      list.filter_map do |row|
        next unless row.is_a?(Hash)

        Input.new(name: row["name"].to_s, label: row["label"].to_s, type: row["type"].to_s,
                  required: row["required"] == true, default: row["default"])
      end
    end

    def declaration_errors(list)
      return [ "inputs must be a list" ] unless list.is_a?(Array)
      return [ "at most #{MAX} inputs" ] if list.size > MAX

      seen = []
      list.flat_map do |row|
        next [ "inputs must be a list of objects" ] unless row.is_a?(Hash)

        name = row["name"].to_s
        next [ "#{name}: the name must be lowercase like region" ] unless name.match?(NAME)
        next [ "#{name}: is declared twice" ] if seen.include?(name)

        seen << name
        row_errors(name, row)
      end
    end

    def coerce(input, raw)
      case input.type
      when Modules::PortTypes::STRING then coerce_string(raw)
      when Modules::PortTypes::NUMBER then coerce_number(raw)
      when Modules::PortTypes::INTEGER then coerce_integer(raw)
      when Modules::PortTypes::BOOLEAN then coerce_boolean(raw)
      when Modules::PortTypes::DATE then coerce_date(raw)
      when Modules::PortTypes::DATETIME then coerce_datetime(raw)
      when Modules::PortTypes::RECORD then coerce_record(raw)
      else [ nil, "has an unknown type" ]
      end
    end

    def resolve(workflow, values)
      inputs = declared(workflow)
      return Result.new(context: {}, errors: [], missing: []) if inputs.empty?

      values.nil? ? resolve_unattended(inputs) : resolve_form(inputs, values.to_h.stringify_keys)
    end

    def missing_from(workflow, values)
      given = values.to_h
      declared(workflow).select { |input| input.required && !given.key?(input.name) }
    end

    def missing_message(inputs)
      inputs.map do |input|
        "The run has no value for #{input.label} (input.#{input.name}): it is required and has no default."
      end.join(" ")
    end

    def empty_value?(raw) = raw.nil? || (raw.is_a?(String) && raw.strip.empty?)

    def resolve_unattended(inputs)
      values = {}
      missing = []
      inputs.each do |input|
        if input.default.nil?
          missing << input if input.required
        else
          value, error = coerce(input, input.default)
          if error then missing << input if input.required else values[input.name] = value end
        end
      end
      Result.new(context: { "input" => values }, errors: [], missing: missing)
    end

    def resolve_form(inputs, given)
      values = {}
      errors = []
      inputs.each do |input|
        raw = given[input.name]
        raw = input.default if empty_value?(raw)
        if empty_value?(raw)
          errors << "#{input.label}: is required" if input.required
          next
        end

        value, error = coerce(input, raw)
        error ? errors << "#{input.label}: #{error}" : values[input.name] = value
      end
      unknown = given.keys - inputs.map(&:name)
      unknown.first(UNKNOWN_SHOWN).each { |key| errors << "#{key.to_s.truncate(40)}: is not an input of this workflow" }
      errors << "and #{unknown.size - UNKNOWN_SHOWN} more are not inputs of this workflow" if unknown.size > UNKNOWN_SHOWN
      Result.new(context: { "input" => values }, errors: errors, missing: [])
    end

    def row_errors(name, row)
      errors = []
      errors << "#{name}: type must be one of #{TYPES.join(', ')}" unless TYPES.include?(row["type"])
      label = row["label"]
      errors << "#{name}: the label must be 1 to #{LABEL_MAX} characters" unless label.is_a?(String) && (1..LABEL_MAX).cover?(label.strip.length)
      errors << "#{name}: required must be true or false" unless [ true, false ].include?(row["required"])
      if TYPES.include?(row["type"]) && !row["default"].nil?
        _, error = coerce(Input.new(name: name, label: label.to_s, type: row["type"], required: false, default: nil), row["default"])
        errors << "#{name}: the default #{error}" if error
      end
      errors
    end

    def coerce_string(raw)
      text = raw.is_a?(String) || raw.is_a?(Numeric) || [ true, false ].include?(raw) ? raw.to_s : nil
      return [ nil, "must be plain text" ] if text.nil? || !text.dup.force_encoding(Encoding::UTF_8).valid_encoding?
      return [ nil, "must be at most 4 KB" ] if text.bytesize > Modules::PortBindings::MAX_VALUE_BYTES
      return [ nil, "must be plain text" ] if text.match?(Modules::Manifest::UNSAFE_TEXT)

      [ text, nil ]
    end

    def coerce_number(raw)
      text = raw.is_a?(String) ? raw.strip : nil
      number = text ? (text.match?(DECIMAL) ? Float(text, exception: false) : nil) : raw
      return [ nil, "must be a number" ] unless number.is_a?(Numeric) && number.to_f.finite? && number.abs <= NUMBER_MAX

      whole = number.is_a?(Float) && number == number.floor && number.abs < 2**53
      [ whole ? number.to_i : number, nil ]
    end

    def coerce_integer(raw)
      number, error = coerce_number(raw)
      return [ nil, "must be a whole number" ] if error || !number.is_a?(Integer)

      [ number, nil ]
    end

    def coerce_boolean(raw)
      return [ raw, nil ] if [ true, false ].include?(raw)
      return [ raw == "true", nil ] if %w[true false].include?(raw)

      [ nil, "must be true or false" ]
    end

    def coerce_date(raw)
      text = raw.to_s.strip
      date = text.match?(DATE_FORMAT) ? Date.strptime(text, "%Y-%m-%d") : nil
      date ? [ date.iso8601, nil ] : [ nil, "must be a date like 2026-11-28" ]
    rescue ArgumentError
      [ nil, "must be a date like 2026-11-28" ]
    end

    def coerce_datetime(raw)
      text = raw.to_s.strip
      raise ArgumentError unless text.match?(OFFSET)

      [ Time.iso8601(text).iso8601, nil ]
    rescue ArgumentError
      [ nil, "must be a date and time like 2026-11-28T09:00:00+01:00" ]
    end

    def coerce_record(raw)
      object, refusal = raw.is_a?(String) ? parse_record(raw) : [ raw, nil ]
      return [ nil, refusal ] if refusal
      return [ nil, "must be a JSON object" ] unless object.is_a?(Hash)

      size = record_size(object)
      return [ nil, RECORD_SIZE_REFUSAL ] if size && size > Modules::PortBindings::MAX_VALUE_BYTES

      problem = record_problem(object, 1)
      problem ? [ nil, problem ] : [ object, nil ]
    end

    def parse_record(text)
      # The form pretty-prints a default, which is longer than the compact JSON the 4 KB cap measures.
      return [ nil, RECORD_SIZE_REFUSAL ] if text.bytesize > RECORD_RAW_MAX
      return [ nil, RECORD_TEXT_REFUSAL ] unless text.dup.force_encoding(Encoding::UTF_8).valid_encoding?

      [ JSON.parse(text, max_nesting: RECORD_PARSE_NESTING, allow_duplicate_key: false), nil ]
    rescue JSON::NestingError
      [ nil, RECORD_DEPTH_REFUSAL ]
    rescue JSON::ParserError
      [ nil, (RECORD_DUPLICATE_REFUSAL if repeats_a_key?(text)) ]
    end

    # True when the text is valid JSON that only the duplicate-key rule refused, whatever wording the json gem uses.
    def repeats_a_key?(text)
      JSON.parse(text, max_nesting: RECORD_PARSE_NESTING, allow_duplicate_key: true)
      true
    rescue JSON::JSONError
      false
    end

    # Nil when the object cannot be written as JSON at all (invalid UTF-8, NaN, too deep); the walk then says why.
    def record_size(object)
      object.to_json.bytesize
    rescue JSON::JSONError, EncodingError
      nil
    end

    def record_problem(value, depth)
      case value
      when Hash then hash_problem(value, depth)
      when Array
        return RECORD_DEPTH_REFUSAL if depth > RECORD_DEPTH

        value.each { |item| (problem = record_problem(item, depth + 1)) && (return problem) }
        nil
      when String then unsafe_text?(value) ? RECORD_TEXT_REFUSAL : nil
      when Integer then value.abs > JS_SAFE_INTEGER ? RECORD_NUMBER_REFUSAL : nil
      when Float then value.finite? ? (value.abs > JS_SAFE_INTEGER ? RECORD_NUMBER_REFUSAL : nil) : "numbers must be finite"
      when true, false, nil then nil
      else "must hold only JSON values"
      end
    end

    def unsafe_text?(text) = !text.valid_encoding? || text.match?(RECORD_HIDDEN_TEXT)

    def hash_problem(hash, depth)
      return RECORD_DEPTH_REFUSAL if depth > RECORD_DEPTH

      hash.each do |key, item|
        return "keys must be text" unless key.is_a?(String)
        return "keys must not start with $ or __" if key.valid_encoding? && key.match?(RESERVED_KEY)
        return RECORD_TEXT_REFUSAL if unsafe_text?(key)

        problem = record_problem(item, depth + 1)
        return problem if problem
      end
      nil
    end
  end
end
