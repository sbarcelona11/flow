# frozen_string_literal: true

module Connectors
  module Transports
    # A GET to one https host the author wrote down. The host is read from the URL's literal prefix and checked again
    # once {{…}} values are in, and a secret goes only to a host on the project's allow-list. Always a read.
    class HttpRequest < Transport
      NAME = "Read a URL"
      INPUT_SCHEMA = {
        "type" => "object", "required" => [ "url" ], "additionalProperties" => false,
        "properties" => {
          "url" => { "type" => "string", "maxLength" => 2048 },
          "query" => { "type" => "object", "maxProperties" => 20, "additionalProperties" => { "type" => "string" } },
          "headers" => { "type" => "object", "maxProperties" => 20, "additionalProperties" => { "type" => "string" } }
        }
      }.freeze
      DEFAULT_TIMEOUT_SECONDS = 30
      DEFAULT_MAX_BYTES = 1_048_576
      DEFAULT_SECRET_HEADER = "Authorization"
      INVALID = Object.new.freeze
      NOT_JSON = "The answer is not JSON, but the output is a .json file; name the output .txt or .md."

      transport :http_request, target: "http_request", position: 5

      def connections(_project) = []

      def connection_for(_kind_config, project) = project

      def operations(_connection) = [ operation_named(NAME) ]

      def find_operation(_connection, kind_config)
        operation_named(Egress::RequestCheck.declared_host(kind_config.to_h.dig("arguments", "url")) || NAME)
      end

      def owner(_connection) = NAME

      def label(_connection, operation) = operation.name == NAME ? NAME : "#{NAME} · #{operation.name}"

      def target_name(_connection, _operation) = NAME

      def scope_of(project) = project

      def connection_of(action_call) = action_call.project

      def target_attributes(_connection, _operation) = {}

      def config_label(_kind_config, _project) = NAME

      def recorded_name(kind_config, _operation) = Egress::RequestCheck.declared_host(kind_config.to_h.dig("arguments", "url"))

      def call(connection:, operation:, arguments:, context:)
        redactor = Actions::SecretRedactor.new
        config = context.kind_config.to_h
        send_request(config, arguments, context, redactor)
      rescue StandardError => e
        failed("#{NAME} failed (#{e.class.name}).", redactor)
      end

      private

      def send_request(config, arguments, context, redactor)
        uri, message = build_uri(arguments)
        message ||= request_refusal(config, arguments, uri)
        secret, message = load_secret(config, uri.host, context.project, redactor) unless message
        return failed(message, redactor) if message

        reply = Egress::UrlReader.call(url: uri.to_s, headers: headers_for(config, arguments["headers"], secret),
                                       timeout_seconds: config["timeout_seconds"] || DEFAULT_TIMEOUT_SECONDS,
                                       max_bytes: config["max_bytes"] || DEFAULT_MAX_BYTES, redactor: redactor.method(:redact_text))
        return failed(reply.error, redactor, reply.status) unless reply.ok

        answer(reply, uri.host, config["output_name"].to_s, redactor)
      end

      def operation_named(name)
        Operation.new(key: "http_request", name: name, description: nil, input_schema: INPUT_SCHEMA, output_schema: nil,
                      base_effect: "read", drifted: false)
      end

      def build_uri(arguments)
        url = arguments["url"]
        query = arguments["query"]
        return [ nil, Egress::RequestCheck::URL_MESSAGE ] unless url.is_a?(String)

        uri = URI.parse(url)
        encoded = URI.encode_www_form(query.to_h) if query.is_a?(Hash) && query.any?
        uri.query = [ uri.query, encoded ].compact.join("&") if encoded
        [ uri, nil ]
      rescue URI::InvalidURIError
        [ nil, "The URL is not a valid URL." ]
      end

      def request_refusal(config, arguments, uri)
        declared = Egress::RequestCheck.declared_host(config.dig("arguments", "url"))
        return Egress::RequestCheck::URL_MESSAGE unless declared

        host = Egress::AllowedHosts.normalize(uri.host)
        return "The resolved URL points to #{host} instead of #{declared}." unless host == declared

        (Egress::RequestCheck.header_errors(arguments["headers"]) + Egress::RequestCheck.secret_errors(config) + Egress::RequestCheck.limit_errors(config)).first
      end

      def load_secret(config, host, project, redactor)
        return [ nil, nil ] unless config["secret_id"]

        unless Egress::AllowedHosts.allowed?(project, host)
          return [ nil, "#{Egress::AllowedHosts.normalize(host)} is not on this project's allowed hosts, so a secret can't be sent to it. Add it in Project settings." ]
        end

        item = Egress::RequestCheck.secret_item(project, config["secret_id"])
        return [ nil, Egress::RequestCheck::SECRET_MESSAGE ] unless item

        value = item.decrypted_value
        return [ nil, "The secret #{item.name} has no value." ] if value.blank?

        redactor.add(value).add_literal(header_value(config, value))
        [ value, nil ]
      end

      def header_value(config, secret) = "#{config['secret_prefix']}#{secret}"

      def headers_for(config, given, secret)
        headers = given.to_h.to_h { |name, value| [ name.to_s, value.to_s ] }
        return headers unless secret

        name = config["secret_header"].presence || DEFAULT_SECRET_HEADER
        headers.reject { |existing, _| existing.casecmp?(name) }.merge(name => header_value(config, secret))
      end

      def answer(reply, host, output_name, redactor)
        body = reply.body.to_s.dup.force_encoding(Encoding::UTF_8)
        return failed("The answer from #{host} is not text.", redactor) unless body.valid_encoding? && !body.include?("\0")

        parsed = parse(body)
        return failed(NOT_JSON, redactor) if parsed.equal?(INVALID) && output_name.downcase.end_with?(".json")

        if json?(reply.content_type) && (parsed.is_a?(Hash) || parsed.is_a?(Array))
          Result.new(ok: true, structured: redactor.redact(parsed), status: reply.status, redactor: redactor)
        else
          Result.new(ok: true, text: redactor.redact_text(body), status: reply.status, redactor: redactor)
        end
      end

      def json?(content_type) = content_type.to_s.match?(/json/i)

      def parse(body)
        JSON.parse(body)
      rescue JSON::ParserError
        INVALID
      end

      def failed(message, redactor, status = nil) = Result.new(error: redactor.redact_text(message), status: status, redactor: redactor)
    end
  end
end
