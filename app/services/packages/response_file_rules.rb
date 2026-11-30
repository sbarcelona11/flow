# frozen_string_literal: true

module Packages
  # The rules an operation's `response_files` declaration must satisfy, on plain values, with no database and no network:
  # ApiOperation calls them when a row is written and ConnectorRules on a package's hashes (untrusted input). The readers
  # clamp, because a row written around validation can hold anything.
  module ResponseFileRules
    CONTENT_TYPES = { "image/png" => ".png", "image/jpeg" => ".jpg", "image/webp" => ".webp" }.freeze
    IMAGE_EXTENSIONS = CONTENT_TYPES.values.flat_map { |extension| extension == ".jpg" ? %w[.jpg .jpeg] : [ extension ] }.freeze
    DEFAULT_MAX_BYTES = 20.megabytes
    MAX_MAX_BYTES = 40.megabytes
    MAX_REASON_PATHS = 3
    KEYS = %w[data_path mime_path content_types max_bytes ai_generated model_argument reason_paths].freeze
    FILE_PATH = /\A(?:[A-Za-z0-9_-]{1,64}|\*)(?:\.(?:[A-Za-z0-9_-]{1,64}|\*)){0,7}\z/
    RESERVED_SEGMENTS = %w[__proto__ constructor prototype].freeze

    module_function

    def errors(value, async: false, pagination: false, http_method: "POST")
      errors = []
      if !value.is_a?(Array) || value.size != 1
        errors << "response_files must be a list with one file field"
      elsif !value.first.is_a?(Hash)
        errors << "response_files.0 must be an object"
      else
        errors.concat(field_errors(value.first.stringify_keys))
      end
      errors << "response_files is only for POST operations" unless http_method == "POST"
      errors << "response_files can't be used with async" if async
      errors << "response_files can't be used with pagination" if pagination
      errors
    end

    def field(value)
      entry = value.is_a?(Array) && value.size == 1 ? value.first : nil
      entry.stringify_keys if entry.is_a?(Hash)
    end

    def max_bytes(value)
      declared = field(value)&.dig("max_bytes")
      declared = DEFAULT_MAX_BYTES unless declared.is_a?(Integer) && declared.positive?
      [ declared, MAX_MAX_BYTES ].min
    end

    def extension(value) = CONTENT_TYPES[content_types(value).first]

    def summary(value)
      entry = field(value)
      return unless entry

      { content_types: content_types(value), max_bytes: max_bytes(value), ai_generated: entry["ai_generated"] == true }
    end

    def output_name_error(value, name)
      accepted = accepted_extensions(value)
      return if accepted.empty? || accepted.any? { |extension| name.to_s.downcase.end_with?(extension) }

      "output_name must end in #{accepted.join(', ')} for an operation that returns an image"
    end

    def accepted_extensions(value)
      extensions = content_types(value).filter_map { |type| CONTENT_TYPES[type] }.uniq
      extensions.flat_map { |extension| extension == ".jpg" ? %w[.jpg .jpeg] : [ extension ] }
    end

    def content_types(value) = Array(field(value)&.dig("content_types")).select { |type| CONTENT_TYPES.key?(type) }

    def field_errors(entry)
      errors = (entry.keys - KEYS).map { |key| "response_files.0.#{key} is not a file field setting" }
      errors.concat(path_errors(entry))
      errors.concat(content_type_errors(entry["content_types"]))
      errors.concat(AsyncRules.integer_errors("response_files.0.max_bytes", entry["max_bytes"], 1..MAX_MAX_BYTES)) if entry.key?("max_bytes")
      errors << "response_files.0.ai_generated must be true or false" if entry.key?("ai_generated") && [ true, false ].exclude?(entry["ai_generated"])
      errors.concat(AsyncRules.dot_path_errors("response_files.0.model_argument", entry["model_argument"])) if entry.key?("model_argument")
      errors.concat(reason_path_errors(entry["reason_paths"])) if entry.key?("reason_paths")
      errors
    end

    def path_errors(entry)
      errors = []
      if !entry.key?("data_path")
        errors << "response_files.0.data_path is required"
      elsif !file_path?(entry["data_path"])
        errors << path_message("data_path")
      end
      if entry.key?("mime_path")
        if !file_path?(entry["mime_path"])
          errors << path_message("mime_path")
        elsif file_path?(entry["data_path"])
          errors.concat(mime_path_errors(entry["data_path"], entry["mime_path"]))
        end
      end
      errors
    end

    def mime_path_errors(data_path, mime_path)
      return [ "response_files.0.mime_path must use * where data_path does" ] if data_path.split(".").include?("*") != mime_path.split(".").include?("*")
      return [] if prefix(mime_path) == prefix(data_path)

      [ "response_files.0.mime_path must share data_path's path up to *" ]
    end

    def file_path?(value)
      return false unless value.is_a?(String) && value.match?(FILE_PATH)

      parts = value.split(".")
      parts.count("*") <= 1 && parts.last != "*" && (parts & RESERVED_SEGMENTS).empty?
    end

    def prefix(path)
      parts = path.split(".")
      star = parts.index("*")
      star ? parts.first(star) : parts[0...-1]
    end

    def path_message(key) = "response_files.0.#{key} must be a dot path like data.0.image, with at most one * for the first matching item"

    def content_type_errors(types)
      return [] if types.is_a?(Array) && types.any? && types.all? { |type| CONTENT_TYPES.key?(type) }

      [ "response_files.0.content_types must list image/png, image/jpeg or image/webp" ]
    end

    def reason_path_errors(paths)
      return [] if paths.is_a?(Array) && paths.size.between?(1, MAX_REASON_PATHS) && paths.all? { |path| path.is_a?(String) && path.match?(AsyncRules::DOT_PATH) }

      [ "response_files.0.reason_paths must list 1 to #{MAX_REASON_PATHS} dot paths" ]
    end
  end
end
