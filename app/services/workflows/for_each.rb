# frozen_string_literal: true

module Workflows
  # The settings of a Run a workflow step that repeats its workflow once per item of a list: `kind_config["for_each"]`.
  # Step and the template validator both ask this module, so a package the validator accepts is one the install saves.
  #
  #   items            the list: a `.json` file of an earlier step, or a context key (one binding, like a run input's)
  #   item_key         optional JMESPath over one item, giving it a name that must be unique in the list
  #   max_items        the most items a run may repeat over (the step fails before any starts when the list is longer)
  #   max_parallel     how many items run at once
  #   on_item_failure  continue (default) or fail_fast
  module ForEach
    KEYS = %w[items item_key max_items max_parallel on_item_failure].freeze
    ON_ITEM_FAILURE = %w[continue fail_fast].freeze
    ITEM_KEY_MAX_BYTES = 256
    ITEM_INPUT = "item"
    JSON_FILE = ".json"

    module_function

    def defaults
      { "max_items" => Step::FOR_EACH_DEFAULT_ITEMS, "max_parallel" => Step::FOR_EACH_DEFAULT_PARALLEL, "on_item_failure" => "continue" }
    end

    # The settings as stored: the ones left out take their defaults. Anything that is not an object is left for #errors.
    def normalize(settings)
      return settings unless settings.is_a?(Hash)

      defaults.merge(settings.compact)
    end

    def present?(config) = config.is_a?(Hash) && config.key?("for_each")

    def max_items(config) = config.to_h.dig("for_each", "max_items") || Step::FOR_EACH_DEFAULT_ITEMS

    def max_parallel(config) = config.to_h.dig("for_each", "max_parallel") || Step::FOR_EACH_DEFAULT_PARALLEL

    def on_item_failure(config) = config.to_h.dig("for_each", "on_item_failure") || "continue"

    # What does not depend on the workflow being repeated.
    def errors(settings, package: false)
      return [ "For each must be an object" ] unless settings.is_a?(Hash)

      found = []
      unknown = settings.keys.map(&:to_s) - KEYS
      found << "For each has no setting named #{unknown.first.to_s.truncate(40)}" if unknown.any?
      found.concat(items_errors(settings["items"], package))
      found.concat(item_key_errors(settings["item_key"])) if settings.key?("item_key")
      found.concat(bounded_errors(settings, "max_items", 1..Step::FOR_EACH_MAX_ITEMS))
      found.concat(bounded_errors(settings, "max_parallel", 1..Step::FOR_EACH_MAX_PARALLEL))
      found << "For each on_item_failure must be one of: #{ON_ITEM_FAILURE.join(', ')}" if settings.key?("on_item_failure") && !ON_ITEM_FAILURE.include?(settings["on_item_failure"])
      found
    end

    # The body's run inputs (RunInputs::Input rows) against what the loop hands it: an input named item that takes a record,
    # and none of the step's own inputs naming it.
    def body_errors(declared, inputs)
      found = []
      item = declared.find { |input| input.name == ITEM_INPUT }
      unless item&.type == Modules::PortTypes::RECORD
        found << "The workflow you repeat needs a run input named #{ITEM_INPUT} that takes a #{Modules::PortTypes.friendly(Modules::PortTypes::RECORD)}."
      end
      found << "inputs: #{ITEM_INPUT} is filled in for each item by the For each, so it can't be set here" if inputs.to_h.key?(ITEM_INPUT)
      found
    end

    # [value, nil] for a dotted key of the run's context, or [nil, :unreadable] when the path runs through something that is
    # not an object (a text or a number has no keys), which must fail the item rather than raise.
    def context_value(context, path)
      path.split(".").reduce(context) do |node, key|
        return [ nil, :unreadable ] unless node.nil? || node.is_a?(Hash)

        node&.[](key)
      end.then { |value| [ value, nil ] }
    end

    # The step ids named by the items binding and by the run inputs, for every path that rewrites them.
    def output_step_refs(config)
      Modules::PortBindings.output_step_refs(items_map(config)) + Modules::PortBindings.output_step_refs(config.to_h["inputs"])
    end

    # The config with every step reference (inputs and the items source) replaced by the block's result.
    def remap(config, &block)
      remapped = config.dup
      remapped["inputs"] = Modules::PortBindings.remap(config["inputs"], &block) if config["inputs"].is_a?(Hash)
      if (map = items_map(config))
        remapped["for_each"] = config["for_each"].merge("items" => Modules::PortBindings.remap(map, &block).fetch("items"))
      end
      remapped
    end

    def items_map(config)
      items = config.to_h.dig("for_each", "items") if config.to_h["for_each"].is_a?(Hash)
      items.is_a?(Hash) ? { "items" => items } : nil
    end

    def items_errors(binding, package)
      return [ "For each needs the list to repeat over (items)" ] unless binding.is_a?(Hash)

      shape = Modules::PortBindings.errors({ "items" => binding }, package: package)
      return shape.map { |message| "For each #{message.sub(/\Aport items/, 'items')}" } if shape.any?

      keys = binding.keys.map(&:to_s)
      return [ "For each items must read a .json file of an earlier step or a context key, not typed text" ] if keys.include?("literal")
      return [ "For each items can't carry creates_dependency" ] if keys.include?("creates_dependency")

      file = binding.dig("output", "file")
      file && !file.to_s.downcase.end_with?(JSON_FILE) ? [ "For each items must read a .json file" ] : []
    end

    def item_key_errors(expression)
      return [ "For each item_key must be a JMESPath expression" ] unless expression.is_a?(String) && !expression.strip.empty?
      return [ "For each item_key must be at most #{ITEM_KEY_MAX_BYTES} bytes" ] if expression.bytesize > ITEM_KEY_MAX_BYTES

      Transforms::Expression.errors(expression).map { |message| "For each item_key: #{message}" }
    end

    def bounded_errors(settings, name, range)
      return [] unless settings.key?(name)

      value = settings[name]
      value.is_a?(Integer) && range.cover?(value) ? [] : [ "For each #{name} must be a whole number from #{range.min} to #{range.max}" ]
    end

    private_class_method :items_errors, :item_key_errors, :bounded_errors
  end
end
