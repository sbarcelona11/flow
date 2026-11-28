# frozen_string_literal: true

module Egress
  module RequestCheck
    MAX_ENTRIES = 20
    TIMEOUT_SECONDS = (1..60)
    MAX_BYTES = (1..(10 * 1024 * 1024))
    SECRET_PREFIX_MAX = 20
    CREDENTIAL_HEADERS = %w[authorization proxy-authorization cookie host content-length transfer-encoding connection].freeze
    CONTROL_CHARACTERS = /[\x00-\x08\x0a-\x1f\x7f]/
    BLOCKED_HEADERS = (CREDENTIAL_HEADERS + %w[upgrade te keep-alive x-http-method-override x-http-method x-method-override]).freeze
    HEADER_NAME = /\A[!#$%&'*+\-.^_`|~0-9A-Za-z]{1,100}\z/
    URL_PREFIX = %r{\Ahttps://([A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?)\.?(?::\d{1,5})?(?=[/?#]|\z)}
    PLACEHOLDER = /\A\{\{[^{}]*\}\}\z/
    URL_MESSAGE = "url must start with https:// and a host name, before any {{…}} value"
    ENTRIES_MESSAGE = "query and headers take at most #{MAX_ENTRIES} entries of text each".freeze
    SECRET_MESSAGE = "The secret must be a secret Config Item of this project."

    module_function

    def shape_errors(kind_config)
      config = kind_config.to_h
      arguments = config["arguments"].is_a?(Hash) ? config["arguments"] : {}
      messages = []
      messages << "Only GET is supported." if config.key?("method") && config["method"] != "GET"
      messages << URL_MESSAGE unless declared_host(arguments["url"])
      messages.concat(entry_errors(arguments))
      messages.concat(header_errors(arguments["headers"]))
      messages.concat(limit_errors(config))
      messages.concat(secret_errors(config))
      messages.uniq
    end

    def errors(project, kind_config, check_host: true)
      config = kind_config.to_h
      messages = shape_errors(config)
      return messages unless config["secret_id"]

      messages << SECRET_MESSAGE unless secret_item(project, config["secret_id"])
      host = declared_host(config.dig("arguments", "url"))
      if check_host && host && !AllowedHosts.allowed?(project, host)
        messages << "#{host} is not on this project's allowed hosts, so a secret can't be sent to it. Add it in Project settings."
      end
      messages
    end

    def secret_item(project, id)
      return nil unless id.is_a?(Integer)

      ConfigItem.for_project(project).with_item_type(:secret).find_by(id: id)
    end

    # The host the author wrote down: what comes before the first {{…}} value. A value put in later can't move it.
    def declared_host(url)
      return nil unless url.is_a?(String)

      match = URL_PREFIX.match(url.split("{{", 2).first)
      match && AllowedHosts.normalize(match[1])
    end

    # A name goes to the wire as written, so it must be a bare token: whitespace or a line break in it would end the
    # header, or the request. The block list is read on the trimmed, lowercased name.
    def header_errors(headers)
      return [] unless headers.is_a?(Hash)

      headers.keys.map(&:to_s).filter_map do |name|
        shown = name.strip.gsub(/[^[:graph:]]/, "?")[0, 40]
        if blocked_header?(name)
          "header #{shown} can't be set here; use the secret setting for credentials"
        elsif !valid_header_name?(name)
          "header #{shown} is not a valid header name"
        end
      end
    end

    def valid_header_value?(value) = value.is_a?(String) && value.valid_encoding? && !value.match?(CONTROL_CHARACTERS)

    def valid_header_name?(name) = name.is_a?(String) && HEADER_NAME.match?(name)

    def blocked_header?(name)
      normalized = name.to_s.strip.downcase
      BLOCKED_HEADERS.include?(normalized) || normalized.start_with?("proxy-")
    end

    def limit_errors(config)
      messages = []
      if config.key?("timeout_seconds") && !(config["timeout_seconds"].is_a?(Integer) && TIMEOUT_SECONDS.cover?(config["timeout_seconds"]))
        messages << "timeout_seconds must be an integer between #{TIMEOUT_SECONDS.min} and #{TIMEOUT_SECONDS.max}"
      end
      if config.key?("max_bytes") && !(config["max_bytes"].is_a?(Integer) && MAX_BYTES.cover?(config["max_bytes"]))
        messages << "max_bytes must be an integer between #{MAX_BYTES.min} and #{MAX_BYTES.max}"
      end
      messages
    end

    def secret_errors(config)
      messages = []
      header = config["secret_header"]
      if config.key?("secret_header") && !(valid_header_name?(header) && (header.casecmp?("Authorization") || !blocked_header?(header)))
        messages << "secret_header must be a header name"
      end
      prefix = config["secret_prefix"]
      if config.key?("secret_prefix")
        messages << "secret_prefix must be at most #{SECRET_PREFIX_MAX} characters" unless prefix.is_a?(String) && prefix.length <= SECRET_PREFIX_MAX
        messages << "secret_prefix can't hold a line break" if prefix.is_a?(String) && prefix.match?(/[\r\n\0]/)
      end
      messages
    end

    def entry_errors(arguments)
      bad = %w[query headers].any? do |key|
        entries = arguments[key]
        next false if entries.nil? || (entries.is_a?(String) && PLACEHOLDER.match?(entries))

        !(entries.is_a?(Hash) && entries.size <= MAX_ENTRIES && entries.all? { |name, value| name.is_a?(String) && value.is_a?(String) })
      end
      bad ? [ ENTRIES_MESSAGE ] : []
    end
  end
end
