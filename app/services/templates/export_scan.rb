# frozen_string_literal: true

module Templates
  # What a v2 export checks in the values a person typed, before the package is written: a secret's value must never
  # travel, and a value that names one project's Slack channel or Analytics property is worth an install question.
  module ExportScan
    PROJECT_SPECIFIC = {
      "Slack id" => /\A[CGDU][A-Z0-9]{8,}\z/,
      "GA4 property" => %r{\A(properties/)?\d{6,}\z},
      "Search Console site" => %r{\A(sc-domain:|https?://)}
    }.freeze

    module_function

    def secret_errors(project, definition)
      secrets = project.config_items.with_item_type(:secret).filter_map do |item|
        value = item.decrypted_value.to_s
        [ item.name, value ] if value.length >= Actions::SecretRedactor::LITERAL_SECRET_MIN_LENGTH
      end
      return [] if secrets.empty?

      each_value(definition, arguments: true) do |path, text|
        secrets.filter_map do |name, value|
          "#{path} holds the value of the secret #{name}; reference the secret instead" if text.include?(value)
        end
      end
    end

    def project_specific_notes(definition)
      each_value(definition, arguments: false) do |path, text|
        PROJECT_SPECIFIC.filter_map do |kind, pattern|
          "#{path} looks project-specific (#{kind}); consider an install question ({{inputs.*}})" if text.match?(pattern)
        end
      end
    end

    def each_value(definition, arguments:)
      found = []
      Array(definition["workflows"]).each_with_index do |workflow, i|
        Array(workflow["run_inputs"]).each_with_index do |input, k|
          strings(input["default"], "workflows.#{i}.run_inputs.#{k}.default") { |path, text| found.concat(yield(path, text)) }
        end
        Array(workflow["steps"]).each_with_index do |step, j|
          base = "workflows.#{i}.steps.#{j}"
          step["port_bindings"].to_h.each do |port, binding|
            strings(binding.to_h["literal"], "#{base}.port_bindings.#{port}.literal") { |path, text| found.concat(yield(path, text)) }
          end
          next unless arguments

          strings(step.dig("kind_config", "arguments"), "#{base}.kind_config.arguments") { |path, text| found.concat(yield(path, text)) }
        end
      end
      found
    end

    def strings(value, path, &block)
      case value
      when String then block.call(path, value)
      when Hash then value.each { |key, inner| strings(inner, "#{path}.#{key}", &block) }
      when Array then value.each_with_index { |inner, index| strings(inner, "#{path}.#{index}", &block) }
      end
    end
  end
end
