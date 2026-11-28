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
    LITERAL_TOKENS = [ Composite::PORT_TOKEN, InstructionReferences::SCANNER, Actions::Arguments::PLACEHOLDER ].freeze

    module_function

    def errors(map)
      return [] if map.nil?
      return [ "port bindings must be a map of port names to bindings" ] unless map.is_a?(Hash)

      found = []
      found << "port bindings can name at most #{MAX_PORTS} ports" if map.size > MAX_PORTS
      map.each { |port, binding| found.concat(port_errors(port.to_s, binding)) }
      if output_step_refs(map).size > Step::ACTION_OUTPUT_REFERENCES_MAX
        found << "port bindings can read at most #{Step::ACTION_OUTPUT_REFERENCES_MAX} step outputs"
      end
      found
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

    # Checked per workflow rather than per row: a save writes the instance's steps one at a time, so the rows only
    # agree once all of them are in.
    def verify!(workflow)
      workflow.steps.not_deleted.where.not(composite: nil).group_by { |step| step.composite["instance"] }.each_value do |members|
        reference = members.first.port_bindings
        odd = members.find { |step| step.port_bindings != reference }
        next unless odd

        odd.errors.add(:port_bindings, SHARED_MESSAGE)
        raise ActiveRecord::RecordInvalid, odd
      end
      nil
    end

    def port_errors(port, binding)
      return [ "port name #{port.inspect} is invalid" ] unless port.match?(Manifest::PORT_NAME)
      return [ "port #{port} binding must be an object" ] unless binding.is_a?(Hash)

      keys = binding.keys.map(&:to_s)
      sources = keys & SOURCES
      return [ "port #{port} must have exactly one of #{SOURCES.join(', ')}" ] unless sources.size == 1
      return [ "port #{port} has an unknown key #{(keys - SOURCES - OPTIONS).first}" ] if (keys - SOURCES - OPTIONS).any?

      source = sources.first
      found = source_errors(port, source, binding[source])
      if binding.key?("creates_dependency")
        found << "port #{port} creates_dependency applies to an output source only" unless source == "output"
        found << "port #{port} creates_dependency must be true or false" unless [ true, false ].include?(binding["creates_dependency"])
      end
      found
    end

    def source_errors(port, source, value)
      case source
      when "literal" then literal_errors(port, value)
      when "output" then output_errors(port, value)
      else context_errors(port, value)
      end
    end

    def literal_errors(port, value)
      return [ "port #{port} literal must be text" ] unless value.is_a?(String)
      return [ "port #{port} literal is longer than #{MAX_VALUE_BYTES} bytes" ] if value.bytesize > MAX_VALUE_BYTES
      return [ "port #{port} literal is not valid text" ] if !value.valid_encoding? || value.match?(Manifest::UNSAFE_TEXT)
      return [ "port #{port} literal cannot hold a {{token}}" ] if LITERAL_TOKENS.any? { |token| value.match?(token) }

      []
    end

    def output_errors(port, value)
      unless value.is_a?(Hash) && value.keys.map(&:to_s).sort == %w[file step]
        return [ "port #{port} output must be {step, file}" ]
      end

      step = value["step"]
      found = []
      found << "port #{port} output step must be a step id" unless (step.is_a?(Integer) && step.positive?) ||
                                                                  (step.is_a?(String) && step.match?(InstructionReferences::STEP_KEY))
      found << "port #{port} output file is not a safe relative path" unless SafeRelativePath.valid?(value["file"])
      found
    end

    def context_errors(port, value)
      return [] if value.is_a?(String) && value.match?(Step::CONTEXT_KEY_FORMAT)

      [ "port #{port} context must be a context key such as period.week_start" ]
    end

    private_class_method :port_errors, :source_errors, :literal_errors, :output_errors, :context_errors
  end
end
