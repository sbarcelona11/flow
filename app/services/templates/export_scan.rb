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

    KEY_MASK = "(key)"

    module_function

    # Every string and key the package carries is compared with the project's secret values: the whole definition
    # (workflows, agents, modules, connectors, ...) and every file (block manifests, skill text), as
    # Actions::SecretRedactor does: stripped, a `Bearer <token>` credential on its own, and the JSON-escaped form.
    def secret_errors(project, definition, files = {})
      secrets = project.config_items.with_item_type(:secret).filter_map do |item|
        needles = needles_for(item.decrypted_value.to_s)
        [ item.name, needles ] if needles.any?
      end
      return [] if secrets.empty?

      found = []
      report = lambda do |path, text|
        secrets.each do |name, needles|
          found << "#{path} holds the value of the secret #{name}; reference the secret instead" if needles.any? { |needle| text.include?(needle) }
        end
      end
      definition.each { |key, value| walk(value, key, secrets, &report) }
      files.each do |path, contents|
        report.call("files.#{path}", contents.to_s.dup.force_encoding(Encoding::UTF_8).scrub)
      end
      found
    end

    def needles_for(value)
      credential = value[Actions::SecretRedactor::AUTH_SCHEME, 1]
      [ value, credential ].compact.map(&:strip).select { |literal| literal.length >= Actions::SecretRedactor::LITERAL_SECRET_MIN_LENGTH }
                           .flat_map { |literal| [ literal, literal.to_json[1..-2] ] }.uniq
    end

    def walk(value, path, secrets, &block)
      case value
      when String then block.call(path, value)
      when Hash
        value.each do |key, inner|
          named = segment(key, secrets)
          block.call("#{path}.#{named}", key.to_s) if named == KEY_MASK
          walk(inner, "#{path}.#{named}", secrets, &block)
        end
      when Array then value.each_with_index { |inner, index| walk(inner, "#{path}.#{index}", secrets, &block) }
      end
    end

    # A key that itself holds a secret must not be echoed in a path.
    def segment(key, secrets)
      text = key.to_s
      secrets.any? { |_, needles| needles.any? { |needle| text.include?(needle) } } ? KEY_MASK : text
    end

    def project_specific_notes(definition)
      each_value(definition) do |path, text|
        PROJECT_SPECIFIC.filter_map do |kind, pattern|
          next unless text.match?(pattern)

          advice = path.end_with?(".literal") ? "consider passing it as a run input" : "consider an install question ({{inputs.*}})"
          "#{path} looks project-specific (#{kind}); #{advice}"
        end
      end
    end

    def each_value(definition)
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
          step["kind_config"].to_h["inputs"].to_h.each do |name, binding|
            strings(binding.to_h["literal"], "#{base}.kind_config.inputs.#{name}.literal") { |path, text| found.concat(yield(path, text)) }
          end
        end
      end
      found
    end

    def strings(value, path)
      yield(path, value) if value.is_a?(String)
    end

    private_class_method :needles_for, :walk, :segment, :each_value, :strings
  end
end
