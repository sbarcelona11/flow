# frozen_string_literal: true

module Packages
  # The rules a REST connector and its operations must satisfy, on plain values.
  # ApiConnector and ApiOperation call them when a row is written; the template
  # Validator calls them on a package's hashes, with no database and no network
  # (the package is untrusted input, and the Validator stays free of both).
  module ConnectorRules
    ITEM_KEYS = {
      "none" => [].freeze,
      "bearer" => %w[config_item_name].freeze,
      "api_key_header" => %w[config_item_name header_name].freeze,
      "api_key_query" => %w[config_item_name query_param].freeze,
      "basic" => %w[username_item password_item].freeze,
      "oauth2" => %w[flow token_url authorization_url scopes client_id_item client_secret_item token_auth scope_separator
                     extra_authorize_params].freeze
    }.freeze

    OAUTH_FLOWS = %w[authorization_code client_credentials].freeze
    OAUTH_SCOPE = /\A[\x21\x23-\x5B\x5D-\x7E]{1,200}\z/
    OAUTH_PARAM_NAME = /\A[A-Za-z0-9_.-]{1,64}\z/
    RESERVED_AUTHORIZE_PARAMS = %w[response_type client_id redirect_uri scope state code_challenge code_challenge_method].freeze
    MAX_SCOPES = 50
    MAX_AUTHORIZE_PARAMS = 10

    HOST_LABEL = /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/
    LOCAL_SUFFIXES = %w[.localhost .internal .local .localdomain .lan .home.arpa .intranet .corp .private].freeze
    MAX_URL_BYTES = 2048

    module_function

    # Messages for ApiConnector#base_url, whatever the source of the URL.
    def base_url_shape_errors(url)
      uri = UrlSafetyValidator.safe_parse(url)
      return [] if uri.nil? || url.blank?

      errors = []
      errors << "must have a host" if uri.host.blank?
      errors << "can't carry credentials" if uri.userinfo.present?
      errors << "can't carry a query or fragment" if uri.query || uri.fragment || url.match?(/[?#]/)
      errors
    end

    # With `dns: false` (sync and publish) nothing is resolved, so the host must
    # be a plain public DNS name: an IP literal in any notation, a name with no
    # dot and the local suffixes are refused outright. With `dns: true` (install)
    # the same checks run and the name is then resolved as well.
    def base_url_errors(url, dns: false)
      return [ "is required" ] if url.blank?
      return [ "is too long" ] if url.to_s.bytesize > MAX_URL_BYTES

      errors = base_url_shape_errors(url)
      uri = UrlSafetyValidator.safe_parse(url)
      return errors << "is not a valid URL" if uri.nil?

      errors << "must use https" unless uri.scheme == "https"
      errors.concat(host_syntax_errors(uri.host.to_s.downcase))
      errors.concat(path_errors(uri.path)) if uri.path.present? && uri.path != "/"
      errors.concat(UrlSafetyValidator.errors_for(url, require_https: true)) if dns && errors.empty?
      errors.uniq
    end

    def host_syntax_errors(host)
      return [] if host.blank?
      return [ "cannot point to internal services" ] if UrlSafetyValidator::BLOCKED_HOSTS.include?(host)
      return [ "must be a DNS name, not an IP address" ] if UrlSafetyValidator.ip_or_nil(host) || host.start_with?("[") || numeric_host?(host)
      return [ "cannot point to internal services" ] if host == "localhost" || LOCAL_SUFFIXES.any? { |suffix| host.end_with?(suffix) }

      labels = host.split(".", -1)
      valid = labels.size >= 2 && labels.all? { |label| label.match?(HOST_LABEL) } && labels.last.match?(/[a-z]/) &&
              !labels.last.match?(/\A\h+\z/) && host.length <= 253
      valid ? [] : [ "must be a public DNS name" ]
    end

    # The forms libc's resolver reads as an IPv4 address that IPAddr does not: hex, octal and short dotted ones
    # ("0xa9.0xfe.0xa9.0xfe", "169.254.43518"). Read without any lookup.
    def numeric_host?(host)
      return true if host.split(".").all? { |label| label.match?(/\A(?:0x\h*|\d+)\z/i) }

      Addrinfo.getaddrinfo(host, nil, nil, nil, nil, Socket::AI_NUMERICHOST).any?
    rescue SocketError
      false
    end

    # `strict` is for packages: a key the connector's auth type does not read
    # is refused, since nothing else would stop a literal secret riding in it.
    def auth_config_errors(auth_type, config, strict: false)
      return [ "must be an object" ] unless config.is_a?(Hash)

      errors = case auth_type
      when "bearer" then item_errors(config, "config_item_name", auth_type)
      when "api_key_header"
        item_errors(config, "config_item_name", auth_type) +
          format_errors(config, "header_name", ApiConnector::HEADER_NAME, "is invalid", auth_type) +
          reserved_header_errors(config["header_name"])
      when "api_key_query"
        item_errors(config, "config_item_name", auth_type) +
          format_errors(config, "query_param", ApiConnector::QUERY_PARAM, "is invalid", auth_type)
      when "basic" then item_errors(config, "username_item", auth_type) + item_errors(config, "password_item", auth_type)
      when "oauth2" then oauth2_errors(config)
      else []
      end
      return errors unless strict

      errors + (config.keys.map(&:to_s) - ITEM_KEYS.fetch(auth_type.to_s, [])).map { |key| "#{key} is not used by #{auth_type} auth" }
    end

    # An OAuth endpoint: https, a public DNS name, no credentials or fragment. Only an authorization URL may carry
    # a query (providers put fixed parameters there); a token URL is called with a form body.
    def oauth_url_errors(url, dns: false, allow_query: false)
      return [ "is required" ] if url.blank?
      return [ "is too long" ] if url.to_s.bytesize > MAX_URL_BYTES

      uri = UrlSafetyValidator.safe_parse(url)
      return [ "is not a valid URL" ] if uri.nil?

      errors = []
      errors << "must use https" unless uri.scheme == "https"
      errors << "can't carry credentials" if uri.userinfo.present?
      errors << "can't carry a fragment" if uri.fragment || url.include?("#")
      errors << "can't carry a query" if !allow_query && (uri.query || url.include?("?"))
      errors.concat(host_syntax_errors(uri.host.to_s.downcase))
      errors << "must have a host" if uri.host.blank?
      errors.concat(UrlSafetyValidator.errors_for(url, require_https: true)) if dns && errors.empty?
      errors.uniq
    end

    # What a stored OAuth credential is bound to: when any of it changes, the credential no longer belongs to the connector.
    def oauth_identity(auth_type, auth_config, base_url)
      return unless auth_type.to_s == "oauth2" && auth_config.is_a?(Hash)

      { "origin" => MCPServer.origin_of(base_url), "token_host" => url_host(auth_config["token_url"]),
        "authorization_host" => url_host(auth_config["authorization_url"]), "scopes" => Array(auth_config["scopes"]).sort,
        "client_id_item" => auth_config["client_id_item"], "flow" => auth_config["flow"] }
    end

    def oauth_binding(auth_type, auth_config, base_url)
      identity = oauth_identity(auth_type, auth_config, base_url)
      return unless identity

      identity.merge("client_secret_item" => auth_config["client_secret_item"], "token_auth" => auth_config["token_auth"] || "body")
    end

    def url_host(url)
      URI.parse(url.to_s).host&.downcase&.chomp(".").presence
    rescue URI::InvalidURIError
      nil
    end

    # The Config Item names an auth_config reads, in a hash that passed auth_config_errors.
    def secret_names(auth_type, config)
      return [] unless config.is_a?(Hash)

      ITEM_KEYS.fetch(auth_type.to_s, []).filter_map { |key| config[key] if key.end_with?("item_name", "_item") }.grep(String)
    end

    def oauth2_errors(config)
      flow = config["flow"]
      errors = []
      if flow.blank?
        errors << "flow is required for oauth2 auth"
      elsif OAUTH_FLOWS.exclude?(flow)
        errors << "flow must be authorization_code or client_credentials"
      end
      errors.concat(oauth_url_key_errors(config, "token_url", allow_query: false))
      errors.concat(item_errors(config, "client_id_item", "oauth2"))
      errors.concat(oauth_flow_errors(config, flow)) if OAUTH_FLOWS.include?(flow)
      errors.concat(oauth_secret_errors(config, flow))
      errors.concat(oauth_choice_errors(config))
      errors.concat(scopes_errors(config["scopes"])) if config.key?("scopes")
      errors
    end

    def oauth_flow_errors(config, flow)
      if flow == "authorization_code"
        oauth_url_key_errors(config, "authorization_url", allow_query: true) + authorize_params_errors(config["extra_authorize_params"])
      else
        %w[authorization_url extra_authorize_params].select { |key| config.key?(key) }.map { |key| "#{key} is not used by the client_credentials flow" }
      end
    end

    def oauth_url_key_errors(config, key, allow_query:)
      return [ "#{key} is required for oauth2 auth" ] if config[key].blank?
      return [ "#{key} is not a valid URL" ] unless config[key].is_a?(String)

      oauth_url_errors(config[key], allow_query: allow_query).map { |message| "#{key} #{message}" }
    end

    def oauth_secret_errors(config, flow)
      needed = flow == "client_credentials" || config["token_auth"] == "basic"
      return item_errors(config, "client_secret_item", "oauth2") if needed || config.key?("client_secret_item")

      []
    end

    def oauth_choice_errors(config)
      errors = []
      errors << "token_auth must be body or basic" if config.key?("token_auth") && %w[body basic].exclude?(config["token_auth"])
      errors << "scope_separator must be a space or a comma" if config.key?("scope_separator") && [ " ", "," ].exclude?(config["scope_separator"])
      errors
    end

    def scopes_errors(scopes)
      valid = scopes.is_a?(Array) && scopes.size <= MAX_SCOPES && scopes.all? { |scope| scope.is_a?(String) && scope.match?(OAUTH_SCOPE) }
      valid ? [] : [ "scopes must be a list of up to #{MAX_SCOPES} scope tokens without spaces or quotes" ]
    end

    def authorize_params_errors(params)
      return [] if params.nil?
      return [ "extra_authorize_params must be an object" ] unless params.is_a?(Hash)

      errors = []
      errors << "extra_authorize_params takes at most #{MAX_AUTHORIZE_PARAMS} entries" if params.size > MAX_AUTHORIZE_PARAMS
      params.each do |name, value|
        name = name.to_s
        if RESERVED_AUTHORIZE_PARAMS.include?(name.downcase)
          errors << "extra_authorize_params can't set #{name}"
        elsif !name.match?(OAUTH_PARAM_NAME)
          errors << "extra_authorize_params has an invalid name"
        elsif !value.is_a?(String) || value.length > 200
          errors << "extra_authorize_params #{name} must be text of at most 200 characters"
        end
      end
      errors
    end

    def default_header_errors(headers)
      return [ "must be an object" ] unless headers.is_a?(Hash)

      headers.filter_map do |header, value|
        if !header.to_s.match?(ApiConnector::HEADER_NAME)
          "#{header} is not a valid header name"
        elsif header.to_s.match?(ApiConnector::TRANSPORT_HEADER)
          "#{header} is set by Aixle Flow and can't be overridden"
        elsif header.to_s.match?(ApiConnector::CREDENTIAL_HEADER)
          "#{header} looks like a credential; use the connector's authentication instead"
        elsif !value.is_a?(String) || value.match?(/[\r\n]/)
          "#{header} must be a single-line text value"
        end
      end
    end

    RATE_LIMIT_KEYS = %w[requests per_seconds concurrency].freeze
    RATE_LIMIT_RANGES = { "requests" => 1..10_000, "per_seconds" => 1..86_400, "concurrency" => 1..100 }.freeze

    # nil means no limit. A limit can only slow calls down, so a package may carry one without a reviewer's sign-off.
    def rate_limit_errors(value)
      return [] if value.nil?
      return [ "must be an object" ] unless value.is_a?(Hash)

      keys = value.keys.map(&:to_s)
      errors = (keys - RATE_LIMIT_KEYS).map { |key| "#{key} is not a rate limit setting" }
      errors << "requests is required" unless keys.include?("requests")
      errors << "per_seconds is required" unless keys.include?("per_seconds")
      value.each do |key, entry|
        range = RATE_LIMIT_RANGES[key.to_s]
        next unless range
        next if entry.is_a?(Integer) && range.cover?(entry)

        errors << "#{key} must be a whole number from #{range.min} to #{range.max}"
      end
      errors
    end

    def path_errors(value)
      value = value.to_s
      return [ "can't be blank" ] if value.blank?

      errors = []
      errors << "is too long (maximum #{ApiOperation::PATH_MAX} characters)" if value.length > ApiOperation::PATH_MAX
      return errors << "must be a path starting with / and using only URL-safe characters" unless value.match?(ApiOperation::PATH_FORMAT)

      errors << "can't contain //" if value.include?("//")
      errors << "can't contain an encoded / or \\" if value.match?(/%(2f|5c)/i)
      errors << "can't contain . or .. segments" if value.split("/").any? { |segment| %w[. ..].include?(segment.gsub(/%2e/i, ".")) }
      errors
    end

    def minimum_effect(http_method)
      http_method == "GET" ? "read" : "write"
    end

    def effect_floor_errors(http_method, effect)
      return [] unless ApiOperation::METHODS.include?(http_method) && Step::ACTION_EFFECTS.include?(effect)
      return [] if Step::ACTION_EFFECTS.index(effect) >= Step::ACTION_EFFECTS.index(minimum_effect(http_method))

      [ "can't be lower than #{minimum_effect(http_method)} for a #{http_method} operation" ]
    end

    # [[attribute, message]] for ApiOperation#input_schema and the path placeholders it must declare.
    # `strict` adds what a package must also satisfy: no `$schema`/`$id`/anchors, linear-time
    # patterns and no `format: regex`.
    def input_schema_errors(schema, path, strict: false)
      return [ [ :input_schema, "must be an object schema" ] ] unless schema.is_a?(Hash)

      problems = SchemaHygiene.errors_for(schema)
      problems << Modules::Manifest.schema_problem(schema) if strict && problems.empty? && Modules::Manifest.schema_problem(schema)
      return problems.map { |message| [ :input_schema, message ] } if problems.any?

      properties = schema["properties"]
      return [ [ :input_schema, "properties must be an object" ] ] unless properties.nil? || properties.is_a?(Hash)

      errors = (properties || {}).filter_map do |group, group_schema|
        if ApiOperation::ARGUMENT_GROUPS.exclude?(group)
          [ :input_schema, "can only group arguments as path, query and body (found #{group})" ]
        elsif !group_schema.is_a?(Hash) || group_schema["type"] != "object"
          [ :input_schema, "#{group} must be an object schema" ]
        end
      end
      errors + placeholder_errors(schema, path).map { |message| [ :path, message ] }
    end

    def placeholder_errors(schema, path)
      path_schema = schema.dig("properties", "path")
      path_schema = {} unless path_schema.is_a?(Hash)
      declared = path_schema["properties"].is_a?(Hash) ? path_schema["properties"].keys : []
      required = Array(path_schema["required"])

      path.to_s.scan(ApiOperation::PLACEHOLDER).flatten.uniq.filter_map do |placeholder|
        next if declared.include?(placeholder) && required.include?(placeholder)

        "placeholder {#{placeholder}} must be a required path parameter in the input schema"
      end
    end

    # [[attribute, message]] for an operation given as a hash (string keys). The
    # whole of ApiOperation's rules for one operation, for code that has no record.
    def operation_errors(attrs, strict: true)
      attrs = attrs.to_h.stringify_keys
      errors = []
      errors << [ :name, "is invalid" ] unless attrs["name"].is_a?(String) && attrs["name"].match?(ApiOperation::NAME_FORMAT)
      errors << [ :http_method, "is not included in the list" ] unless ApiOperation::METHODS.include?(attrs["http_method"])
      errors << [ :effect, "is not included in the list" ] unless Step::ACTION_EFFECTS.include?(attrs["effect"])
      errors.concat(effect_floor_errors(attrs["http_method"], attrs["effect"]).map { |message| [ :effect, message ] })
      errors.concat(cost_errors(attrs["cost_cents"]).map { |message| [ :cost_cents, message ] })
      errors.concat(unit_cost_errors(attrs["unit_cost_cents"], attrs["quantity_path"]))
      errors.concat(path_errors(attrs["path"]).map { |message| [ :path, message ] })
      errors.concat(input_schema_errors(attrs["input_schema"], attrs["path"], strict: strict))
      errors.concat(AsyncRules.errors(attrs["async"], http_method: attrs["http_method"]).map { |message| [ :async, message ] }) if attrs.key?("async")
      if attrs.key?("pagination")
        errors.concat(PaginationRules.errors(attrs["pagination"], effect: attrs["effect"], async: attrs["async"].present?).map { |message| [ :pagination, message ] })
      end
      if attrs.key?("response_files")
        errors.concat(ResponseFileRules.errors(attrs["response_files"], async: attrs["async"].present?, pagination: attrs["pagination"].present?,
                                                                  http_method: attrs["http_method"])
                                       .map { |message| [ :response_files, message ] })
      end
      errors
    end

    def cost_errors(value)
      return [] if value.nil?
      return [] if value.is_a?(Integer) && (0..Budgets::MAX_CENTS).cover?(value)

      [ "must be a whole number from 0 to #{Budgets::MAX_CENTS}" ]
    end

    # [[attribute, message]]: a per-unit cost and the argument that counts the units are both set or neither.
    def unit_cost_errors(unit_cost, quantity_path)
      cost_errors(unit_cost).map { |message| [ :unit_cost_cents, message ] } + unit_pairing_errors(unit_cost, quantity_path)
    end

    # The pairing and the path, for a caller that checks the cost's own range itself.
    def unit_pairing_errors(unit_cost, quantity_path)
      errors = []
      errors.concat(AsyncRules.dot_path_errors("quantity_path", quantity_path).map { |message| [ :quantity_path, message ] }) unless quantity_path.nil?
      errors << [ :quantity_path, "is required with unit_cost_cents" ] if quantity_path.nil? && !unit_cost.nil?
      errors << [ :unit_cost_cents, "is required with quantity_path" ] if unit_cost.nil? && !quantity_path.nil?
      errors
    end

    def item_errors(config, key, auth_type)
      format_errors(config, key, ApiConnector::ITEM_NAME, "must name a Config Item (uppercase letters, digits, underscores)", auth_type)
    end

    def format_errors(config, key, format, message, auth_type)
      value = config[key]
      if value.blank?
        [ "#{key} is required for #{auth_type} auth" ]
      elsif !value.is_a?(String) || !value.match?(format)
        [ "#{key} #{message}" ]
      else
        []
      end
    end

    def reserved_header_errors(name)
      return [] unless name.is_a?(String) && (name.match?(ApiConnector::TRANSPORT_HEADER) || name.match?(ApiConnector::FRAMING_HEADER))

      [ "header_name #{name} is set by Aixle Flow and can't carry the API key" ]
    end
  end
end
