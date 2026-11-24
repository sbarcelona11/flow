# frozen_string_literal: true

module Packages
  # The rules an operation's `async` section must satisfy, on plain values, with no database and no network:
  # ApiOperation calls them when a row is written and SectionCheck on a package's hashes (untrusted input).
  module AsyncRules
    MAX_DEADLINE_SECONDS = 86_400
    MIN_DEADLINE_SECONDS = 60
    DEFAULT_MEDIA_BYTES = 100.megabytes
    MAX_MEDIA_BYTES = 500.megabytes
    MAX_RESULT_HOSTS = 10

    SECTION_KEYS = %w[handle status result result_hosts idempotency_header poll_hint_seconds deadline_seconds].freeze
    HANDLE_KEYS = %w[body_path header].freeze
    STATUS_KEYS = %w[path state_path done_values failed_values error_path].freeze
    RESULT_KEYS = %w[result_path result_url_path content_types max_bytes cost_path cost_multiplier].freeze
    DOT_PATH = /\A[A-Za-z0-9_-]{1,64}(?:\.[A-Za-z0-9_-]{1,64}){0,7}\z/
    CONTENT_TYPE = %r{\A[a-z0-9][a-z0-9!#$&^_.+-]{0,126}/[a-z0-9][a-z0-9!#$&^_.+-]{0,126}\z}
    MAX_VALUES = 20
    MAX_VALUE_LENGTH = 64
    MAX_COST_MULTIPLIER = 10_000
    # CREDENTIAL_HEADER matches anything ending in "key", which is what the standard idempotency header is called.
    IDEMPOTENCY_NAME = /\A(?:x-)?idempotency-key\z/i

    module_function

    # `http_method:` is part of the contract; no rule depends on it yet.
    def errors(async, **)
      return [ "must be an object" ] unless async.is_a?(Hash)

      async = async.stringify_keys
      errors = (async.keys - SECTION_KEYS).map { |key| "#{key} is not an async setting" }
      errors.concat(handle_errors(async["handle"]))
      errors.concat(status_errors(async["status"]))
      errors.concat(result_errors(async["result"]))
      errors.concat(result_host_errors(async["result_hosts"]))
      errors.concat(idempotency_errors(async["idempotency_header"]))
      errors.concat(integer_errors("poll_hint_seconds", async["poll_hint_seconds"], 1..3600)) if async.key?("poll_hint_seconds")
      errors.concat(deadline_errors(async["deadline_seconds"]))
      errors
    end

    # A row that bypassed validation can hold anything: fall back to the default and never exceed the platform ceiling.
    def media_max_bytes(async)
      declared = Integer(section(async, "result")["max_bytes"], exception: false)
      declared = DEFAULT_MEDIA_BYTES unless declared&.positive?
      [ declared, MAX_MEDIA_BYTES ].min
    end

    def deadline_seconds(async) = Integer(async.to_h.stringify_keys["deadline_seconds"], exception: false)

    def result_hosts(async) = Array(async.to_h.stringify_keys["result_hosts"]).filter_map { |host| host.to_s.downcase.presence }

    def section(async, key)
      value = async.to_h.stringify_keys[key]
      value.is_a?(Hash) ? value.stringify_keys : {}
    end

    def handle_errors(handle)
      return [ "handle is required" ] unless handle.is_a?(Hash)

      handle = handle.stringify_keys
      errors = (handle.keys - HANDLE_KEYS).map { |key| "handle.#{key} is not a handle setting" }
      given = HANDLE_KEYS & handle.keys
      return errors << "handle must name exactly one of body_path and header" unless given.one?

      if given.first == "body_path"
        errors.concat(dot_path_errors("handle.body_path", handle["body_path"]))
      elsif !handle["header"].is_a?(String) || !handle["header"].match?(ApiConnector::HEADER_NAME)
        errors << "handle.header is not a valid header name"
      end
      errors
    end

    def status_errors(status)
      return [ "status is required" ] unless status.is_a?(Hash)

      status = status.stringify_keys
      errors = (status.keys - STATUS_KEYS).map { |key| "status.#{key} is not a status setting" }
      errors.concat(status_path_errors(status["path"]))
      errors.concat(dot_path_errors("status.state_path", status["state_path"]))
      errors.concat(dot_path_errors("status.error_path", status["error_path"])) if status.key?("error_path")
      done = value_list_errors("status.done_values", status["done_values"])
      failed = value_list_errors("status.failed_values", status["failed_values"])
      errors.concat(done).concat(failed)
      both = Array(status["done_values"]) & Array(status["failed_values"])
      errors << "status.done_values and status.failed_values can't both name #{both.first.inspect}" if done.empty? && failed.empty? && both.any?
      errors
    end

    def status_path_errors(path)
      return [ "status.path is required" ] if path.blank?

      errors = ConnectorRules.path_errors(path).map { |message| "status.path #{message}" }
      placeholders = path.to_s.scan(ApiOperation::PLACEHOLDER).flatten
      errors << "status.path must use {handle} and no other placeholder" unless placeholders.any? && placeholders.all?("handle")
      errors
    end

    def result_errors(result)
      return [ "result is required" ] unless result.is_a?(Hash)

      result = result.stringify_keys
      errors = (result.keys - RESULT_KEYS).map { |key| "result.#{key} is not a result setting" }
      given = %w[result_path result_url_path] & result.keys
      return errors << "result must name exactly one of result_path and result_url_path" unless given.one?

      errors.concat(dot_path_errors("result.#{given.first}", result[given.first]))
      errors.concat(content_type_errors(result, given.first))
      errors.concat(dot_path_errors("result.cost_path", result["cost_path"])) if result.key?("cost_path")
      errors.concat(integer_errors("result.cost_multiplier", result["cost_multiplier"], 1..MAX_COST_MULTIPLIER)) if result.key?("cost_multiplier")
      errors.concat(max_bytes_errors(result["max_bytes"])) if result.key?("max_bytes")
      errors
    end

    def content_type_errors(result, kind)
      types = result["content_types"]
      return [] if types.nil? && kind == "result_path"
      return [ "result.content_types is required with result_url_path" ] if types.nil?

      errors = value_list_errors("result.content_types", types)
      return errors if errors.any?

      types.reject { |type| type.match?(CONTENT_TYPE) }.map { |type| "result.content_types #{type.inspect} must look like type/subtype" }
    end

    def max_bytes_errors(value)
      return [ "result.max_bytes must be a whole number of bytes" ] unless value.is_a?(Integer) && value.positive?
      return [] if value <= MAX_MEDIA_BYTES

      [ "result.max_bytes can't be more than #{MAX_MEDIA_BYTES / 1.megabyte} MB" ]
    end

    def result_host_errors(hosts)
      return [] if hosts.nil?
      return [ "result_hosts must be a list of host names" ] unless hosts.is_a?(Array) && hosts.all?(String)
      return [ "result_hosts can name at most #{MAX_RESULT_HOSTS} hosts" ] if hosts.size > MAX_RESULT_HOSTS

      hosts.flat_map { |host| host.blank? ? [ "must be a public DNS name" ] : ConnectorRules.host_syntax_errors(host.downcase) }
           .map { |message| "result_hosts #{message}" }
    end

    def idempotency_errors(name)
      return [] if name.nil?
      return [ "idempotency_header is not a valid header name" ] unless name.is_a?(String) && name.match?(ApiConnector::HEADER_NAME)
      return [ "idempotency_header #{name} looks like a credential header" ] if name.match?(ApiConnector::CREDENTIAL_HEADER) && !name.match?(IDEMPOTENCY_NAME)
      return [ "idempotency_header #{name} is set by Aixle Flow and can't be overridden" ] if name.match?(ApiConnector::TRANSPORT_HEADER) || name.match?(ApiConnector::FRAMING_HEADER)

      []
    end

    def deadline_errors(value)
      return [ "deadline_seconds is required" ] if value.nil?

      integer_errors("deadline_seconds", value, MIN_DEADLINE_SECONDS..MAX_DEADLINE_SECONDS)
    end

    def integer_errors(label, value, range)
      return [] if value.is_a?(Integer) && range.cover?(value)

      [ "#{label} must be a whole number from #{range.min} to #{range.max}" ]
    end

    def dot_path_errors(label, value)
      return [] if value.is_a?(String) && value.match?(DOT_PATH)

      [ "#{label} must be a dot path like data.0.url (letters, digits, _ and -, at most 8 parts)" ]
    end

    def value_list_errors(label, values)
      unless values.is_a?(Array) && values.any? && values.size <= MAX_VALUES && values.all? { |value| value.is_a?(String) && value.present? && value.length <= MAX_VALUE_LENGTH }
        return [ "#{label} must list 1 to #{MAX_VALUES} values of at most #{MAX_VALUE_LENGTH} characters" ]
      end

      []
    end
  end
end
