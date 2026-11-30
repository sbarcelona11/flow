# frozen_string_literal: true

module Modules
  # The one place that says what file an action block writes and which out port a file name stands for. A block over an
  # operation that returns an image writes `<port>.png` (the first declared type decides the extension), any other
  # block `<port>.json`.
  module BlockOutput
    IMAGE_EXTENSIONS = Packages::ResponseFileRules::IMAGE_EXTENSIONS
    PORT_EXTENSIONS = ([ ".json" ] + IMAGE_EXTENSIONS).freeze

    module_function

    def file_name(entry)
      port = entry.ports.to_h.fetch("out", {}).keys.first
      "#{port}#{extension(entry.target)}" if port
    end

    def port_of(file)
      name = file.to_s
      extension = PORT_EXTENSIONS.find { |candidate| name.downcase.end_with?(candidate) }
      extension ? name[0, name.length - extension.length] : name
    end

    def image_file?(file) = IMAGE_EXTENSIONS.any? { |extension| file.to_s.downcase.end_with?(extension) }

    def image?(entry) = !entry.target&.response_file.nil?

    def accepted_names(entry)
      port = entry.ports.to_h.fetch("out", {}).keys.first
      types = entry.target&.response_file&.dig(:content_types)
      return [] unless port && types

      Packages::ResponseFileRules.accepted_extensions([ { "content_types" => types } ]).map { |extension| "#{port}#{extension}" }
    end

    def name_error(target, name)
      types = target&.response_file&.dig(:content_types)
      Packages::ResponseFileRules.output_name_error([ { "content_types" => types } ], name) if types
    end

    def extension(target)
      type = target&.response_file&.dig(:content_types)&.first
      Packages::ResponseFileRules::CONTENT_TYPES.fetch(type, ".json")
    end
  end
end
