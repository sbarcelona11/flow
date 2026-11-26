# frozen_string_literal: true

module Packages
  # The rules an operation's `pagination` section must satisfy, on plain values, with no database and no network:
  # ApiOperation calls them when a row is written and ConnectorRules on a package's hashes (untrusted input).
  module PaginationRules
    MAX_PAGES = 50
    DEFAULT_MAX_PAGES = 10
    MAX_SIZE = 1000

    KINDS = %w[cursor page offset link_header].freeze
    COMMON_KEYS = %w[kind items_path max_pages].freeze
    KIND_KEYS = {
      "cursor" => %w[cursor_param next_cursor_path],
      "page" => %w[page_param start_page size_param size],
      "offset" => %w[offset_param limit_param limit],
      "link_header" => []
    }.freeze
    REQUIRED_KEYS = {
      "cursor" => %w[cursor_param next_cursor_path],
      "page" => %w[page_param],
      "offset" => %w[offset_param limit_param limit],
      "link_header" => []
    }.freeze
    PARAM_KEYS = %w[cursor_param page_param size_param offset_param limit_param].freeze
    PATH_KEYS = %w[items_path next_cursor_path].freeze

    module_function

    def errors(config, effect:, async: false)
      return [ "must be an object" ] unless config.is_a?(Hash)

      config = config.stringify_keys
      kind = config["kind"]
      return [ "kind must be one of #{KINDS.join(', ')}" ] unless KINDS.include?(kind)

      errors = []
      errors << "only read operations can paginate" unless effect == "read"
      errors << "an asynchronous operation can't paginate" if async
      errors.concat(key_errors(config, kind))
      errors.concat(value_errors(config))
      errors.concat(AsyncRules.integer_errors("max_pages", config["max_pages"], 1..MAX_PAGES)) if config.key?("max_pages")
      errors
    end

    def max_pages(config)
      declared = Integer(config.to_h.stringify_keys["max_pages"], exception: false)
      declared&.between?(1, MAX_PAGES) ? declared : DEFAULT_MAX_PAGES
    end

    def key_errors(config, kind)
      errors = (config.keys - COMMON_KEYS - KIND_KEYS.fetch(kind)).map { |key| "#{key} is not used by #{kind} pagination" }
      errors.concat(REQUIRED_KEYS.fetch(kind).reject { |key| config.key?(key) }.map { |key| "#{key} is required for #{kind} pagination" })
      errors << "size and size_param go together" if kind == "page" && config.key?("size") != config.key?("size_param")
      errors
    end

    def value_errors(config)
      errors = PARAM_KEYS.select { |key| config.key?(key) }.flat_map { |key| param_errors(key, config[key]) }
      errors.concat(PATH_KEYS.select { |key| config.key?(key) }.flat_map { |key| AsyncRules.dot_path_errors(key, config[key]) })
      errors.concat(AsyncRules.integer_errors("size", config["size"], 1..MAX_SIZE)) if config.key?("size")
      errors.concat(AsyncRules.integer_errors("limit", config["limit"], 1..MAX_SIZE)) if config.key?("limit")
      errors << "start_page must be 0 or 1" if config.key?("start_page") && [ 0, 1 ].exclude?(config["start_page"])
      errors
    end

    def param_errors(key, value)
      return [] if value.is_a?(String) && value.length <= 128 && value.match?(ApiConnector::QUERY_PARAM)

      [ "#{key} must be a query parameter name (letters, digits, _, - and .)" ]
    end
  end
end
