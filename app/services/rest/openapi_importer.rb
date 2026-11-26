# frozen_string_literal: true

require "net/http"

module Rest
  class OpenapiImporter
    MAX_BYTES = 2.megabytes
    MAX_OPERATIONS = 500
    MAX_NESTING = 64
    NODE_BUDGET = 200_000
    REF_DEPTH = 16
    OPEN_TIMEOUT = 10
    READ_TIMEOUT = 30
    FETCH_DEADLINE = 60
    MAX_PARAMETERS = 200
    VERBS = %w[get put post delete patch head options trace].freeze
    JSON_MEDIA = %r{\Aapplication/(?:[\w.-]+\+)?json\z}i
    NAME_KEYED = %w[properties patternProperties dependentSchemas].freeze
    DROPPED_KEYS = (SchemaHygiene::FORBIDDEN_KEYS + %w[$id $schema $anchor $comment]).freeze
    TEXT_KEYS = %w[description title summary].freeze
    LABEL_MAX = 200
    MAX_SERVER_ENTRIES = 50
    MAX_SCHEMES = 50
    MAX_SERVER_URL = 2_048
    MAX_PLACEHOLDERS = 20
    HINT_KEYS = 20
    MAX_DISCOVERIES = 3
    MAX_SCOPE_KEYS = 200
    OAUTH_FLOWS = { "authorizationcode" => "authorization_code", "clientcredentials" => "client_credentials" }.freeze
    CURSOR_PARAMS = %w[cursor page_token pageToken after starting_after].freeze
    NEXT_CURSOR_KEYS = %w[next_cursor nextCursor next_page_token nextPageToken].freeze
    SIZE_PARAMS = %w[per_page page_size pageSize].freeze
    PAGE_SIZE = 100

    TOO_LARGE = "This document is larger than 2 MB."
    EXPANDS = "This document expands to more than the import limit. Import a smaller part of the document."
    TOO_DEEP = "This document nests too deeply to import."
    UNSUPPORTED = "Only OpenAPI 3.0 and 3.1 documents can be imported."
    ALIASES = "This document uses YAML aliases (*name), which the import does not accept."

    def self.from_text(text) = new(parse(text)).import

    def self.from_url(url) = from_text(fetch(url))

    def self.parse(text)
      text = text.to_s
      raise ImportError, TOO_LARGE if text.bytesize > MAX_BYTES

      text = text.dup.force_encoding(Encoding::UTF_8)
      raise ImportError, "This document is not UTF-8 text." unless text.valid_encoding?

      text.lstrip.start_with?("{", "[") ? parse_json(text) : parse_yaml(text)
    end

    def self.parse_json(text)
      JSON.parse(text, max_nesting: MAX_NESTING)
    rescue JSON::NestingError
      raise ImportError, TOO_DEEP
    rescue JSON::ParserError
      raise ImportError, "This document is not valid JSON or YAML."
    end

    def self.parse_yaml(text)
      check_yaml_tree(Psych.parse(text))
      plain(Psych.safe_load(text, permitted_classes: [ Date, Time ], permitted_symbols: [], aliases: false))
    rescue Psych::SyntaxError => e
      raise ImportError, "This document is not valid JSON or YAML (line #{e.line}, column #{e.column})."
    rescue Psych::DisallowedClass
      raise ImportError, "This document uses a YAML type the import does not accept; only plain strings, numbers, " \
                         "booleans, dates, lists and maps are allowed."
    end

    def self.plain(value)
      case value
      when Hash then value.to_h { |key, child| [ plain(key).to_s, plain(child) ] }
      when Array then value.map { |child| plain(child) }
      when Date, Time then value.iso8601
      else value
      end
    end

    def self.check_yaml_tree(tree)
      stack = tree ? [ [ tree, 0 ] ] : []
      while (entry = stack.pop)
        node, depth = entry
        raise ImportError, ALIASES if node.is_a?(Psych::Nodes::Alias)
        raise ImportError, TOO_DEEP if depth > MAX_NESTING

        Array(node.children).each { |child| stack << [ child, depth + 1 ] }
      end
    end

    def self.from_discovery(url) = parse_json(fetch(url))

    def self.fetch(url)
      uri = vetted_uri(url)
      http = SafeHttp.http_for(uri, open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT)
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.max_retries = 0
      body = +""
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      request = Net::HTTP::Get.new(uri, "Accept" => "application/json, application/yaml, text/yaml, */*;q=0.1",
                                        "Accept-Encoding" => "identity")
      http.start do |connection|
        connection.request(request) do |response|
          check_status(response.code.to_i)
          response.read_body do |chunk|
            body << chunk
            raise ImportError, TOO_LARGE if body.bytesize > MAX_BYTES
            if Process.clock_gettime(Process::CLOCK_MONOTONIC) - started > FETCH_DEADLINE
              raise ImportError, "The document took longer than #{FETCH_DEADLINE} seconds to download."
            end
          end
        end
      end
      body
    rescue SafeHttp::UnsafeUrl => e
      raise ImportError, "The document URL #{e.message}."
    rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, SocketError, SystemCallError, IOError,
           OpenSSL::SSL::SSLError, Zlib::Error => e
      raise ImportError, "The document could not be fetched (#{e.class.name.demodulize})."
    end

    def self.vetted_uri(url)
      uri = URI.parse(url.to_s.strip)
      raise ImportError, "The document URL must use https." unless uri.is_a?(URI::HTTPS) && uri.host.present?
      raise ImportError, "The document URL can't include a user name or password." if uri.userinfo

      errors = UrlSafetyValidator.errors_for(uri.to_s, require_https: true)
      raise ImportError, "The document URL #{errors.to_sentence}." if errors.any?

      uri
    rescue URI::InvalidURIError
      raise ImportError, "The document URL is not a valid URL."
    end

    def self.check_status(status)
      return if status.between?(200, 299)
      raise ImportError, "The document URL redirected (#{status}); enter the document's final URL." if status.between?(300, 399)

      raise ImportError, "The document URL answered #{status}."
    end

    private_class_method :parse_json, :parse_yaml, :plain, :check_yaml_tree, :vetted_uri, :check_status

    def initialize(document)
      @document = document
      @warnings = ImportResult::Warnings.new
      @budget = NODE_BUDGET
      @names = ImportResult::Names.new
      @cycles = Set.new
    end

    def import
      raise ImportError, UNSUPPORTED unless @document.is_a?(Hash) && @document["openapi"].to_s.match?(/\A3\.[01](?:\.|\z)/)

      items = path_items
      count = items.sum { |_, item| operations_of(item).size }
      if count > MAX_OPERATIONS
        raise ImportError, "This document lists #{count} operations; the import takes at most #{MAX_OPERATIONS}."
      end

      base_url = server_url
      drafts = items.flat_map do |path, item|
        operations_of(item).filter_map { |verb, operation| draft(path, verb, operation, item["parameters"]) }
      end
      servers = server_list
      suggestions = auth_suggestions
      ImportResult.new(base_url: base_url, operations: drafts, warnings: @warnings.to_a, servers: servers,
                       auth_suggestions: suggestions.to_a)
    end

    private

    def path_items
      paths = @document["paths"]
      return [] unless paths.is_a?(Hash)

      paths.filter_map do |path, item|
        spend!
        item = deref(item)
        [ path.to_s, item ] if item.is_a?(Hash)
      end
    end

    def operations_of(item)
      item.select { |verb, operation| VERBS.include?(verb.to_s) && operation.is_a?(Hash) }
    end

    # A server's variables multiply: the document is capped at 2 MB, so the template, the number of placeholders
    # and each default are bounded before anything is expanded.
    def expanded_server(server)
      return nil unless server.is_a?(Hash) && server["url"].is_a?(String)

      template = server["url"]
      return too_complex if template.bytesize > MAX_SERVER_URL || template.count("{") > MAX_PLACEHOLDERS

      variables = server["variables"].is_a?(Hash) ? server["variables"] : {}
      url = template.gsub(/\{([^{}]*)\}/) do
        variable = variables[Regexp.last_match(1)]
        variable.is_a?(Hash) ? variable["default"].to_s[0, MAX_SERVER_URL + 1] : ""
      end
      url.bytesize > MAX_SERVER_URL ? too_complex : url.chomp("/")
    end

    def too_complex
      note("A server URL is too long or has too many variables; it was left out.")
      nil
    end

    # Every https server a connector could use. The first one is already explained by server_url when it
    # is not https or carries credentials, so only the others get that warning.
    def server_list
      raw = @document["servers"].is_a?(Array) ? @document["servers"].first(MAX_SERVER_ENTRIES) : []
      raw.each_with_index.with_object([]) do |(server, index), kept|
        url = expanded_server(server)
        next if url.nil? || kept.size >= ImportResult::MAX_SERVERS

        vetted, reason = userinfo?(url) ? [ nil, :credentials ] : ImportResult.vet_server(url)
        if vetted then kept << vetted
        elsif reason == :unsafe then note("The server #{server_host(url)} points to a private or internal address and was left out.")
        elsif index.positive? && reason == :credentials then note("A server URL includes a user name or password; it was left out.")
        elsif index.positive? then note("The server #{server_host(url)} is not an https URL and was left out.")
        end
      end.uniq
    end

    def server_host(url)
      host = URI.parse(url).host
      host.present? ? label_text(host, 100) : "URL"
    rescue URI::InvalidURIError, Regexp::TimeoutError
      "URL"
    end

    def auth_suggestions
      suggestions = ImportResult::AuthSuggestions.new
      schemes = @document.dig("components", "securitySchemes") if @document["components"].is_a?(Hash)
      return suggestions unless schemes.is_a?(Hash)

      schemes.first(MAX_SCHEMES).each do |name, scheme|
        spend!
        scheme = deref(scheme)
        suggest_auth(suggestions, label_text(name, 60), scheme) if scheme.is_a?(Hash)
      end
      suggestions
    end

    def suggest_auth(suggestions, name, scheme)
      case scheme["type"].to_s.downcase
      when "http" then suggest_http(suggestions, name, scheme["scheme"].to_s.downcase)
      when "apikey" then suggest_api_key(suggestions, name, scheme)
      when "oauth2" then suggest_oauth2(suggestions, name, scheme)
      when "openidconnect" then suggest_openid_connect(suggestions, name, scheme)
      end
    end

    def suggest_oauth2(suggestions, name, scheme)
      flows = scheme["flows"].is_a?(Hash) ? scheme["flows"] : {}
      supported = false
      flows.first(10).each do |flow_name, flow|
        flow_name = flow_name.to_s
        kind = OAUTH_FLOWS[flow_name.downcase]
        if kind.nil?
          note("The security scheme #{name} uses the #{label_text(flow_name, 30)} OAuth flow, which is not supported.")
        elsif flow.is_a?(Hash)
          supported = true
          suggest_oauth_flow(suggestions, name, kind, flow["tokenUrl"], flow["authorizationUrl"], flow["scopes"].is_a?(Hash) ? flow["scopes"].first(MAX_SCOPE_KEYS).map(&:first) : [])
        end
      end
      note("The security scheme #{name} has no OAuth flow that is supported; set up authentication by hand.") unless supported
    end

    def suggest_openid_connect(suggestions, name, scheme)
      discovered = discover(scheme["openIdConnectUrl"])
      if discovered
        scopes = discovered["scopes_supported"].is_a?(Array) ? discovered["scopes_supported"] : []
        return if suggest_oauth_flow(suggestions, name, "authorization_code", discovered["token_endpoint"], discovered["authorization_endpoint"], scopes)
      end
      note("Set the sign-in URLs of #{name} by hand.")
    end

    def discover(url)
      return nil if url.blank? || !url.is_a?(String) || Packages::ConnectorRules.oauth_url_errors(url, allow_query: true).any?

      @discovered ||= {}
      return @discovered[url] if @discovered.key?(url)
      return nil if @discovered.size >= MAX_DISCOVERIES

      document = begin
        self.class.from_discovery(url)
      rescue ImportError
        nil
      end
      @discovered[url] = document.is_a?(Hash) ? document : nil
    end

    def suggest_oauth_flow(suggestions, name, kind, token_url, authorization_url, scope_names)
      authorization_code = kind == "authorization_code"
      unless oauth_url_ok?(token_url, allow_query: false)
        note("The security scheme #{name} has a token URL that can't be used; set up authentication by hand.")
        return false
      end
      if authorization_code && !oauth_url_ok?(authorization_url, allow_query: true)
        note("The security scheme #{name} has an authorization URL that can't be used; set up authentication by hand.")
        return false
      end

      scopes = scope_names.select { |scope| scope.is_a?(String) && scope.match?(Packages::ConnectorRules::OAUTH_SCOPE) }
                          .uniq.first(Packages::ConnectorRules::MAX_SCOPES)
      suggestions.add("oauth2", oauth2: { flow: kind, token_url: token_url, authorization_url: authorization_code ? authorization_url : nil,
                                          scopes: scopes })
      true
    end

    def oauth_url_ok?(url, allow_query:)
      url.is_a?(String) && Packages::ConnectorRules.oauth_url_errors(url, allow_query: allow_query).empty?
    end

    def suggest_http(suggestions, name, http_scheme)
      case http_scheme
      when "bearer" then suggestions.add("bearer")
      when "basic" then suggestions.add("basic")
      else note("The security scheme #{name} uses #{label_text(http_scheme, 30)} authentication, which is not supported yet.")
      end
    end

    def suggest_api_key(suggestions, name, scheme)
      key = scheme["name"].to_s
      case scheme["in"].to_s
      when "header"
        if !key.match?(ApiConnector::HEADER_NAME) || key.length > 100
          note("The security scheme #{name} names a header that is not a usable header name.")
        elsif key.match?(ApiConnector::TRANSPORT_HEADER) || key.match?(ApiConnector::FRAMING_HEADER)
          note("The security scheme #{name} names the header #{key}, which can't carry an API key.")
        else
          suggestions.add("api_key_header", header_name: key)
        end
      when "query"
        if key.match?(ApiConnector::QUERY_PARAM) && key.length <= 100
          suggestions.add("api_key_query", query_param: key)
        else
          note("The security scheme #{name} names a query parameter that is not a usable name.")
        end
      else note("The security scheme #{name} sends its key in a cookie, which is not supported.")
      end
    end

    def server_url
      server = @document["servers"].is_a?(Array) ? @document["servers"].first : nil
      url = expanded_server(server)
      return nil if url.nil?

      if userinfo?(url)
        note("The first server URL includes a user name or password; it was not used.")
        return nil
      end
      return url if https_base?(url)

      note("The first server URL is not an https URL; enter the base URL yourself.")
      nil
    end

    def userinfo?(url)
      scheme = %r{\A[a-z][a-z0-9+.-]*://}i
      return url.include?("@") unless url.match?(scheme)

      url.sub(scheme, "").split(%r{[/\\?#]}, 2).first.to_s.include?("@")
    end

    def https_base?(url)
      uri = URI.parse(url)
      uri.is_a?(URI::HTTPS) && uri.host.present? && uri.userinfo.nil? && uri.query.nil? && uri.fragment.nil?
    rescue URI::InvalidURIError, Regexp::TimeoutError
      false
    end

    def draft(path, verb, operation, shared_parameters)
      method = verb.to_s.upcase
      label = "#{method} #{label_text(path)}"
      return skip(label, "only GET, POST, PUT, PATCH and DELETE can be imported") if ApiOperation::METHODS.exclude?(method)

      path_errors = ApiOperation.path_errors(path)
      return skip(label, "its path #{path_errors.first}") if path_errors.any?

      listed = [ shared_parameters, operation["parameters"] ].sum { |list| list.is_a?(Array) ? list.size : 0 }
      return skip(label, "it lists more than #{MAX_PARAMETERS} parameters") if listed > MAX_PARAMETERS

      schema = catch(:too_deep) { input_schema(path, operation, shared_parameters, label) }
      return skip(label, "its input schema nests deeper than #{SchemaHygiene::MAX_DEPTH} levels") if schema.nil?

      errors = SchemaHygiene.errors_for(schema)
      return skip(label, "its input schema #{errors.to_sentence}") if errors.any?

      effect = ApiOperation.minimum_effect_for(method)
      ImportResult::Draft.new(
        name: @names.claim(operation["operationId"], "#{method.downcase} #{path}"), http_method: method, path: path,
        summary: ImportResult.text(operation["summary"]), description: ImportResult.text(operation["description"]),
        input_schema: schema, effect: effect, tag: tag_of(operation),
        response_hint: response_hint(operation), pagination: pagination_for(method, effect, operation, shared_parameters)
      )
    end

    def pagination_for(method, effect, operation, shared_parameters)
      return nil unless method == "GET" && effect == "read"

      queries = parameters(shared_parameters, operation["parameters"]).filter_map { |p| p["name"] if p["in"] == "query" }
      response = success_response(operation)
      properties = response_properties(response)
      config = pagination_config(queries, properties, response)
      return nil unless config

      items = response_items_path(response, properties)
      config = config.merge("items_path" => items) if items
      [ config, config.except("items_path") ].find { |candidate| Packages::PaginationRules.errors(candidate, effect: "read").empty? }
    end

    def pagination_config(queries, properties, response)
      cursor = queries.find { |name| CURSOR_PARAMS.include?(name) }
      next_key = NEXT_CURSOR_KEYS.find { |key| properties&.key?(key) }
      size = queries.find { |name| SIZE_PARAMS.include?(name) }
      if cursor && next_key
        { "kind" => "cursor", "cursor_param" => cursor, "next_cursor_path" => next_key }
      elsif queries.include?("page")
        { "kind" => "page", "page_param" => "page" }.merge(size ? { "size_param" => size, "size" => PAGE_SIZE } : {})
      elsif queries.include?("offset") && queries.include?("limit")
        { "kind" => "offset", "offset_param" => "offset", "limit_param" => "limit", "limit" => PAGE_SIZE }
      elsif response.is_a?(Hash) && deref(response["headers"]).is_a?(Hash) && deref(response["headers"]).keys.first(HINT_KEYS).any? { |key| key.to_s.casecmp?("link") }
        { "kind" => "link_header" }
      end
    end

    def success_response(operation)
      responses = deref(operation["responses"])
      return nil unless responses.is_a?(Hash)

      code = responses.first(HINT_KEYS).map { |key, _| key.to_s }.grep(/\A2\d\d\z/).min
      response = code && deref(responses[code])
      response.is_a?(Hash) ? response : nil
    end

    def response_schema(response)
      content = response.is_a?(Hash) ? deref(response["content"]) : nil
      return nil unless content.is_a?(Hash)

      _, media = content.first(HINT_KEYS).find { |type, _| type.to_s.split(";").first.to_s.strip.match?(JSON_MEDIA) }
      schema = media.is_a?(Hash) ? deref(media["schema"]) : nil
      schema.is_a?(Hash) ? schema : nil
    end

    def response_properties(response)
      properties = response_schema(response)&.dig("properties")
      properties.is_a?(Hash) ? properties : nil
    end

    def response_items_path(response, properties)
      return nil unless properties && response_schema(response)["type"] != "array"

      properties.first(HINT_KEYS * 5).each do |key, value|
        spend!
        property = deref(value)
        return key.to_s if property.is_a?(Hash) && property["type"] == "array"
      end
      nil
    end

    def tag_of(operation)
      tag = Array(operation["tags"]).first
      tag.is_a?(String) ? label_text(tag, ImportResult::TAG_MAX).strip.presence : nil
    end

    # Both levels are bounded and cached by object: a $ref lets every operation share one huge responses or content map.
    def response_hint(operation)
      responses = deref(operation["responses"])
      return nil unless responses.is_a?(Hash)

      @hints ||= {}.compare_by_identity
      return @hints[responses] if @hints.key?(responses)

      @hints[responses] = hint_for(responses)
    end

    def hint_for(responses)
      codes = responses.first(HINT_KEYS).map { |code, _| spend!.then { code.to_s } }
      success = codes.grep(/\A2\d\d\z/).min
      response = success && deref(responses[success])
      content = response.is_a?(Hash) ? response["content"] : nil
      return nil unless content.is_a?(Hash)

      types = content.first(HINT_KEYS).map { |type, _| spend!.then { type.to_s.split(";").first.to_s.strip } }
      if types.any? { |type| type.match?(JSON_MEDIA) } then "json"
      elsif types.any? { |type| type.downcase.start_with?("text/") } then "text"
      end
    end

    def skip(label, reason)
      note("#{label} is skipped: #{reason}.")
      nil
    end

    def input_schema(path, operation, shared_parameters, label)
      groups = { "path" => object_group, "query" => object_group }
      required = []
      placeholders = path.scan(ApiOperation::PLACEHOLDER).flatten.uniq

      parameters(shared_parameters, operation["parameters"]).each do |parameter|
        spend!
        name = parameter["name"]
        case parameter["in"]
        when "path"
          add_property(groups["path"], name, parameter_schema(parameter, label, string_default: true), required: true) if placeholders.include?(name)
        when "query"
          add_property(groups["query"], name, parameter_schema(parameter, label), required: parameter["required"] == true)
        when "header", "cookie"
          note("#{label} drops the #{parameter['in']} parameter #{label_text(name)}; set fixed headers on the connector instead.")
        end
      end
      placeholders.each do |name|
        add_property(groups["path"], name, { "type" => "string" }, required: true) unless groups["path"]["properties"].key?(name)
      end

      body, body_required = request_body(operation["requestBody"], label)
      groups["body"] = body if body

      properties = groups.select { |name, group| name == "body" || group["properties"].any? }
      required << "path" if placeholders.any?
      required << "query" if groups["query"]["required"]&.any?
      required << "body" if body && body_required
      { "type" => "object", "properties" => properties }.merge(required.any? ? { "required" => required } : {})
    end

    def object_group = { "type" => "object", "properties" => {} }

    def add_property(group, name, schema, required:)
      group["properties"][name] = schema
      (group["required"] ||= []) << name if required
    end

    def parameters(shared, own)
      merged = {}
      [ shared, own ].each do |list|
        next unless list.is_a?(Array)

        list.each do |parameter|
          spend!
          parameter = deref(parameter)
          next unless parameter.is_a?(Hash) && parameter["name"].is_a?(String) && parameter["name"].present?

          merged[[ parameter["name"], parameter["in"] ]] = parameter
        end
      end
      merged.values
    end

    def parameter_schema(parameter, label, string_default: false)
      schema = parameter["schema"].is_a?(Hash) ? clean(resolve(parameter["schema"]), label) : {}
      schema = { "type" => "string" }.merge(schema) if schema.empty? || (string_default && !schema.key?("type"))
      description = ImportResult.text(parameter["description"])
      schema = schema.merge("description" => description) if description && !schema.key?("description")
      schema
    end

    def request_body(body, label)
      body = deref(body)
      return [ nil, false ] unless body.is_a?(Hash) && body["content"].is_a?(Hash)

      content = body["content"]
      media, media_object = content.find { |type, _| type.to_s.split(";").first.to_s.strip.match?(JSON_MEDIA) }
      if media.nil?
        types = content.keys.first(3).map { |type| label_text(type, 60) }.join(", ")
        note("#{label} drops its #{types} request body; only JSON bodies can be imported.") if content.any?
        return [ nil, false ]
      end

      schema = media_object.is_a?(Hash) && media_object["schema"].is_a?(Hash) ? clean(resolve(media_object["schema"]), label) : {}
      unless object_type?(schema["type"])
        note("#{label} drops its request body; only a JSON object body can be imported.")
        return [ nil, false ]
      end

      [ schema.merge("type" => "object"), body["required"] == true ]
    end

    def object_type?(type)
      type.nil? || type == "object" || (type.is_a?(Array) && type.include?("object"))
    end

    def deref(node, hops = 0)
      return node unless ref?(node)
      raise ImportError, EXPANDS if hops > REF_DEPTH

      deref(pointer(node["$ref"]), hops + 1)
    end

    def resolve(node, chain = [], depth = 0)
      spend!
      throw :too_deep if depth > MAX_NESTING

      case node
      when Hash then ref?(node) ? resolve_ref(node, chain, depth) : resolve_hash(node, chain, depth)
      when Array then node.map { |value| resolve(value, chain, depth + 1) }
      else node
      end
    end

    def ref?(node) = node.is_a?(Hash) && node["$ref"].is_a?(String)

    def resolve_hash(node, chain, depth)
      node.each_with_object({}) { |(key, value), out| out[key.to_s] = resolve(value, chain, depth + 1) }
    end

    def resolve_ref(node, chain, depth)
      ref = node["$ref"]
      target = pointer(ref)
      if chain.include?(ref) || chain.size >= REF_DEPTH
        note("#{label_text(ref)} refers back to itself or nests references too deeply; that part accepts any value.") if @cycles.add?(ref)
        return {}
      end

      resolved = resolve(target, chain + [ ref ], depth)
      siblings = node.except("$ref")
      return resolved unless resolved.is_a?(Hash) && siblings.any?

      resolved.merge(resolve_hash(siblings, chain, depth))
    end

    def pointer(ref)
      unless ref.is_a?(String) && ref.start_with?("#")
        raise ImportError, "This document refers to #{label_text(ref.to_s)}; only references inside the document (#/…) " \
                           "can be imported."
      end

      ref.delete_prefix("#").split("/").drop(1).reduce(@document) do |node, token|
        key = URI.decode_uri_component(token).gsub("~1", "/").gsub("~0", "~")
        case node
        when Hash then node.fetch(key) { node.fetch(key.to_i, nil) if key.match?(/\A\d+\z/) }
        when Array then key.match?(/\A\d+\z/) ? node[key.to_i] : nil
        end.tap { |found| raise ImportError, "This document refers to #{label_text(ref)}, which it does not contain." if found.nil? }
      end
    end

    def spend!
      @budget -= 1
      raise ImportError, EXPANDS if @budget.negative?
    end

    def clean(schema, label)
      case schema
      when Hash
        schema.each_with_object({}) do |(key, value), out|
          next if DROPPED_KEYS.include?(key)

          if non_finite?(value)
            note("#{label} drops the #{label_text(key, 60)} keyword: it is not a finite number.")
          elsif TEXT_KEYS.include?(key)
            text = ImportResult.text(value)
            out[key] = text if text
          elsif NAME_KEYED.include?(key) && value.is_a?(Hash)
            out[key] = value.transform_values { |child| clean(child, label) }
          else
            out[key] = clean(value, label)
          end
        end.then { |cleaned| exclusive_bounds(cleaned) }
      when Array then schema.map { |value| clean(value, label) }
      else schema
      end
    end

    def non_finite?(value)
      case value
      when Float then !value.finite?
      when Array then value.any? { |child| non_finite?(child) }
      else false
      end
    end

    def exclusive_bounds(schema)
      { "exclusiveMinimum" => "minimum", "exclusiveMaximum" => "maximum" }.each do |exclusive, bound|
        next unless [ true, false ].include?(schema[exclusive])

        if schema[exclusive] && schema[bound].is_a?(Numeric)
          schema[exclusive] = schema.delete(bound)
        else
          schema.delete(exclusive)
        end
      end
      schema
    end

    def label_text(value, max = LABEL_MAX)
      value.to_s.scrub.gsub(/[[:cntrl:]\p{Cf}]/, " ")[0, max]
    end

    def note(message)
      @warnings << message
    end
  end
end
