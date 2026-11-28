# frozen_string_literal: true

module Modules
  # The port bindings of a block instance: a map of port name to the one source that fills it. Every step of the
  # instance stores the same map (`steps.port_bindings`, NULL for an instance that predates bindings), so a step
  # carries what it needs at run time without a lookup record.
  module PortBindings
    SOURCES = %w[literal output context].freeze
    MAX_VALUE_BYTES = 4.kilobytes
    MAX_PORTS = 64
    OPTIONS = %w[creates_dependency].freeze
    SHARED_MESSAGE = "steps of one block must share the same port bindings"
    ORPHAN_MESSAGE = "port bindings belong to a block instance, but this step has no block"
    MAX_CONTEXT_LENGTH = 255
    MAX_FILE_LENGTH = 255
    MAX_STEP_LENGTH = 64
    MAX_STEP_ID = (2**63) - 1
    PACKAGE_STEP_KEY = /\A[a-z][a-z0-9_]*\z/
    NUMERIC_STEP = /\A[1-9]\d*\z/
    WHOLE_OUTPUT = /\A\{\{output:([^:{}\n]+):([^{}\n]+)\}\}\z/
    WHOLE_CONTEXT = /\A\{\{context:([^{}\n]+)\}\}\z/

    Unmaterializable = Class.new(StandardError)

    module_function

    # `package: true` is the shape inside a template package, where an output names its step by package key.
    def errors(map, package: false)
      return [] if map.nil?
      return [ "port bindings must be a map of port names to bindings" ] unless map.is_a?(Hash)

      found = []
      found << "port bindings can name at most #{MAX_PORTS} ports" if map.size > MAX_PORTS
      map.each { |port, binding| found.concat(port_errors(port.to_s, binding, package)) }
      if output_step_refs(map).size > Step::ACTION_OUTPUT_REFERENCES_MAX
        found << "port bindings can read at most #{Step::ACTION_OUTPUT_REFERENCES_MAX} step outputs"
      end
      found
    end

    def source_from(value)
      case value
      when Hash then value.deep_stringify_keys
      when String then string_source(value)
      else value
      end
    end

    def normalize_step(ref)
      ref.is_a?(String) && ref.length <= MAX_STEP_LENGTH && ref.match?(NUMERIC_STEP) && ref.to_i <= MAX_STEP_ID ? ref.to_i : ref
    end

    def materialize_literals(text, map)
      text.gsub(Composite::PORT_TOKEN) do
        literal = map.to_h.dig(Regexp.last_match(1), "literal")
        literal.nil? ? Regexp.last_match(0) : literal
      end
    end

    def materialize(text, map, whole:)
      text.gsub(Composite::PORT_TOKEN) do
        name = Regexp.last_match(1)
        binding = map.to_h[name]
        next(whole ? "" : name) if binding.nil?

        if binding["output"] then "{{output:#{binding['output']['step']}:#{binding['output']['file']}}}"
        elsif binding["context"] then "{{context:#{binding['context']}}}"
        else binding["literal"].to_s
        end
      end
    end

    # The ports of `dropped` (a map a step no longer carries) written into `text`; a token it does not bind stays.
    # Agent text never resolves `{{context:key}}`, so a context binding there raises Unmaterializable.
    def materialize_dropped(text, dropped, whole:, agent:)
      return text if text.nil? || dropped.blank?

      text.gsub(Composite::PORT_TOKEN) do
        token = Regexp.last_match(0)
        binding = dropped[Regexp.last_match(1)]
        next token unless binding.is_a?(Hash)
        raise Unmaterializable, "port #{Regexp.last_match(1)} reads #{binding['context']} from the start of the run, which text cannot hold; connect it again or edit the text" if agent && binding["context"]

        materialize(token, dropped, whole: whole)
      end
    end

    def output_step_refs(map)
      return [] unless map.is_a?(Hash)

      map.values.filter_map do |binding|
        output = binding["output"] if binding.is_a?(Hash)
        output["step"] if output.is_a?(Hash)
      end
    end

    # nil stays nil and {} stays {}: a legacy instance and an instance with nothing bound are different things.
    def remap(map)
      return map unless map.is_a?(Hash)

      map.transform_values do |binding|
        next binding unless binding.is_a?(Hash) && binding["output"].is_a?(Hash)

        binding.merge("output" => binding["output"].merge("step" => yield(binding["output"]["step"])))
      end
    end

    # The map without the ports whose output step the block does not keep; nil stays nil.
    def prune(map)
      return map unless map.is_a?(Hash)

      map.reject do |_, binding|
        binding.is_a?(Hash) && binding["output"].is_a?(Hash) && !yield(binding["output"]["step"])
      end
    end

    # Checked per workflow rather than per row: a save writes the instance's steps one at a time, so the rows only
    # agree once all of them are in.
    def verify!(workflow)
      orphan = workflow.steps.not_deleted.where(composite: nil).where.not(port_bindings: nil).first
      if orphan
        orphan.errors.add(:port_bindings, ORPHAN_MESSAGE)
        raise ActiveRecord::RecordInvalid, orphan
      end
      workflow.steps.not_deleted.where.not(composite: nil).group_by { |step| step.composite["instance"] }.each_value do |members|
        reference = members.first.port_bindings
        odd = members.find { |step| step.port_bindings != reference }
        next unless odd

        odd.errors.add(:port_bindings, SHARED_MESSAGE)
        raise ActiveRecord::RecordInvalid, odd
      end
      nil
    end

    def string_source(value)
      if (match = WHOLE_OUTPUT.match(value))
        { "output" => { "step" => normalize_step(match[1]), "file" => match[2] } }
      elsif (match = WHOLE_CONTEXT.match(value))
        { "context" => match[1] }
      else
        { "literal" => value }
      end
    end

    def port_errors(port, binding, package)
      return [ "port name #{port.inspect} is invalid" ] unless port.match?(Manifest::PORT_NAME)
      return [ "port #{port} binding must be an object" ] unless binding.is_a?(Hash)

      keys = binding.keys.map(&:to_s)
      sources = keys & SOURCES
      return [ "port #{port} must have exactly one of #{SOURCES.join(', ')}" ] unless sources.size == 1
      return [ "port #{port} has an unknown key #{(keys - SOURCES - OPTIONS).first}" ] if (keys - SOURCES - OPTIONS).any?

      source = sources.first
      found = source_errors(port, source, binding[source], package)
      if binding.key?("creates_dependency")
        found << "port #{port} creates_dependency applies to an output source only" unless source == "output"
        found << "port #{port} creates_dependency must be true or false" unless [ true, false ].include?(binding["creates_dependency"])
      end
      found
    end

    def source_errors(port, source, value, package)
      case source
      when "literal" then literal_errors(port, value)
      when "output" then output_errors(port, value, package)
      else context_errors(port, value)
      end
    end

    def literal_errors(port, value)
      return [ "port #{port} literal must be text" ] unless value.is_a?(String)
      return [ "port #{port} literal is longer than #{MAX_VALUE_BYTES} bytes" ] if value.bytesize > MAX_VALUE_BYTES
      return [ "port #{port} literal is not valid text" ] if !value.valid_encoding? || value.match?(Manifest::UNSAFE_TEXT)
      return [ "port #{port} literal cannot hold {{ }}" ] if value.include?("{{")

      []
    end

    def output_errors(port, value, package)
      unless value.is_a?(Hash) && value.keys.map(&:to_s).sort == %w[file step]
        return [ "port #{port} output must be {step, file}" ]
      end

      step = value["step"]
      found = []
      found << "port #{port} output step must be a step id" unless step_ref_valid?(step, package)
      unless SafeRelativePath.valid?(value["file"]) && value["file"].length <= MAX_FILE_LENGTH
        found << "port #{port} output file is not a safe relative path of at most #{MAX_FILE_LENGTH} characters"
      end
      found
    end

    def context_errors(port, value)
      return [] if value.is_a?(String) && value.length <= MAX_CONTEXT_LENGTH && value.match?(Step::CONTEXT_KEY_FORMAT)

      [ "port #{port} context must be a context key such as period.week_start" ]
    end

    def step_ref_valid?(step, package)
      return step.is_a?(String) && step.length <= MAX_STEP_LENGTH && step.match?(PACKAGE_STEP_KEY) if package

      (step.is_a?(Integer) && step.positive? && step <= MAX_STEP_ID) ||
        (step.is_a?(String) && step.length <= MAX_STEP_LENGTH && step.match?(InstructionReferences::STEP_KEY) &&
          (!step.match?(NUMERIC_STEP) || step.to_i <= MAX_STEP_ID))
    end

    private_class_method :string_source, :step_ref_valid?, :port_errors, :source_errors, :literal_errors, :output_errors, :context_errors
  end
end
