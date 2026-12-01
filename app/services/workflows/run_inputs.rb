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
      return [ nil, "must be at most 4 KB" ] if raw.is_a?(String) && raw.bytesize > Modules::PortBindings::MAX_VALUE_BYTES

      object = raw.is_a?(String) ? parse_record(raw) : raw
      return [ nil, "must be a JSON object" ] unless object.is_a?(Hash) && record_safe?(object, 1)
      return [ nil, "must be at most 4 KB" ] if object.to_json.bytesize > Modules::PortBindings::MAX_VALUE_BYTES

      [ object, nil ]
    end

    def parse_record(text)
      return nil unless text.dup.force_encoding(Encoding::UTF_8).valid_encoding?

      JSON.parse(text, max_nesting: RECORD_DEPTH, allow_duplicate_key: false)
    rescue JSON::ParserError, EncodingError
      nil
    end

    def record_safe?(value, depth)
      case value
      when Hash
        depth <= RECORD_DEPTH && value.all? do |key, item|
          key.is_a?(String) && !key.match?(RESERVED_KEY) && !key.match?(Modules::Manifest::UNSAFE_TEXT) && record_safe?(item, depth + 1)
        end
      when Array then depth <= RECORD_DEPTH && value.all? { |item| record_safe?(item, depth + 1) }
      when String then !value.match?(Modules::Manifest::UNSAFE_TEXT)
      when Integer, Float then value.to_f.finite? && value.abs <= NUMBER_MAX
      when true, false, nil then true
      else false
      end
    end
  end
end
