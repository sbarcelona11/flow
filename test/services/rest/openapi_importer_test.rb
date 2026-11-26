# frozen_string_literal: true

require "test_helper"

module Rest
  class OpenapiImporterTest < ActiveSupport::TestCase
    def document(paths, components: {}, servers: [ { "url" => "https://api.example.com" } ], version: "3.0.3")
      { "openapi" => version, "info" => { "title" => "t", "version" => "1" }, "servers" => servers,
        "paths" => paths, "components" => components }.to_json
    end

    def get_operation(extra = {})
      { "get" => { "responses" => { "200" => { "description" => "ok" } } }.merge(extra) }
    end

    def assert_saves(draft)
      connector = create(:api_connector)
      operation = ApiOperation.new(api_connector: connector, name: draft.name, path: draft.path, effect: draft.effect,
                                   origin: "web", reviewed_at: Time.current, input_schema: draft.input_schema, summary: draft.summary,
                                   description: draft.description).tap { |op| op.http_method = draft.http_method }
      assert operation.valid?, "#{draft.name}: #{operation.errors.full_messages.to_sentence}"
    end

    def import_error(&)
      assert_raises(ImportError, &).message
    end

    test "imports a petstore 3.0 document" do
      result = OpenapiImporter.from_text(file_fixture("openapi/petstore.json").read)

      assert_equal "https://petstore.example.com/v1", result.base_url
      by_name = result.operations.index_by(&:name)
      assert_equal %w[create_pets delete_pets_pet_id list_pets show_pet_by_id upload_photo], by_name.keys.sort

      list = by_name["list_pets"]
      assert_equal [ "GET", "/pets", "read", "List all pets" ], [ list.http_method, list.path, list.effect, list.summary ]
      assert_equal({ "type" => "integer", "format" => "int32", "description" => "How many items to return" },
                   list.input_schema.dig("properties", "query", "properties", "limit"))

      show = by_name["show_pet_by_id"]
      assert_equal "/pets/{petId}", show.path
      assert_equal [ "petId" ], show.input_schema.dig("properties", "path", "required")

      create = by_name["create_pets"]
      assert_equal [ "POST", "write" ], [ create.http_method, create.effect ]
      assert_equal [ "name" ], create.input_schema.dig("properties", "body", "required")
      assert_includes create.input_schema["required"], "body"

      upload = by_name["upload_photo"]
      assert_nil upload.input_schema.dig("properties", "body")
      assert_equal "write", by_name["delete_pets_pet_id"].effect

      assert(result.warnings.any? { |w| w.include?("X-Request-Id") && w.include?("header") })
      assert(result.warnings.any? { |w| w.include?("PUT /pets/{petId}/photo") && w.include?("image/png") })
      result.operations.each { |draft| assert_saves(draft) }
    end

    test "imports YAML" do
      result = OpenapiImporter.from_text(file_fixture("openapi/petstore.yaml").read)

      assert_equal %w[list_pets show_pet_by_id], result.operations.map(&:name)
      assert_equal "https://petstore.example.com/v1", result.base_url
      result.operations.each { |draft| assert_saves(draft) }
    end

    test "resolves local refs and stops on a cycle" do
      components = { "schemas" => {
        "Node" => { "type" => "object", "properties" => { "label" => { "$ref" => "#/components/schemas/Label" },
                                                          "child" => { "$ref" => "#/components/schemas/Node" } } },
        "Label" => { "type" => "string", "maxLength" => 40 }
      } }
      paths = { "/nodes" => { "post" => {
        "operationId" => "createNode",
        "requestBody" => { "content" => { "application/json" => { "schema" => { "$ref" => "#/components/schemas/Node" } } } },
        "responses" => {}
      } } }

      result = OpenapiImporter.from_text(document(paths, components: components))
      body = result.operations.first.input_schema.dig("properties", "body")

      assert_equal({ "type" => "string", "maxLength" => 40 }, body.dig("properties", "label"))
      assert_equal({}, body.dig("properties", "child"))
      assert(result.warnings.any? { |w| w.include?("#/components/schemas/Node") })
      assert_not_includes result.operations.first.input_schema.to_json, "$ref"
      assert_saves(result.operations.first)
    end

    test "refuses a ref explosion" do
      schemas = { "L0" => { "type" => "string" } }
      (1..40).each do |i|
        schemas["L#{i}"] = { "type" => "object", "properties" => { "a" => { "$ref" => "#/components/schemas/L#{i - 1}" },
                                                                   "b" => { "$ref" => "#/components/schemas/L#{i - 1}" } } }
      end
      paths = { "/x" => { "post" => { "requestBody" => { "content" => { "application/json" =>
        { "schema" => { "$ref" => "#/components/schemas/L40" } } } }, "responses" => {} } } }

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      message = import_error { OpenapiImporter.from_text(document(paths, components: { "schemas" => schemas })) }

      assert_equal "This document expands to more than the import limit. Import a smaller part of the document.", message
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
    end

    def assert_quick(limit: 2)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      result = begin
        yield
      rescue ImportError
        nil
      end
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, limit
      assert_operator result.warnings.size, :<=, 101 if result
      result
    end

    test "many parameters on one operation finish quickly" do
      parameters = (1..30_000).map { |i| { "name" => "q#{i}", "in" => "query", "required" => true } }

      result = assert_quick { OpenapiImporter.from_text(document({ "/x" => get_operation("parameters" => parameters) })) }

      assert(result.warnings.any? { |w| w.include?("GET /x") && w.include?("200 parameters") })
      assert_empty result.operations
    end

    test "a path item referenced many times finishes quickly with capped warnings" do
      headers = (1..20_000).map { |i| { "name" => "h#{i}", "in" => "header" } }
      big = { "parameters" => headers, "get" => { "responses" => {} } }
      paths = (1..99).to_h { |i| [ "/p#{i}", { "$ref" => "#/components/pathItems/Big" } ] }
      paths["/many/{a}"] = get_operation("parameters" => (1..150).map { |i| { "name" => "h#{i}", "in" => "header" } })

      result = assert_quick do
        OpenapiImporter.from_text(document(paths, components: { "pathItems" => { "Big" => big } }, version: "3.1.0"))
      end

      assert_equal 101, result.warnings.size
      assert_match(/… and \d+ more warnings\./, result.warnings.last)
    end

    test "a server URL with a user name or password is never echoed" do
      probes = [
        [ { "url" => "http://user:SECRETPW@api.example.com" } ],
        [ { "url" => "https://{h}/v1", "variables" => { "h" => { "default" => "user:SECRETPW@api.example.com" } } } ],
        [ { "url" => "user:SECRETPW@api.example.com/v1" } ],
        [ { "url" => "https:\\\\user:SECRETPW@api.example.com" } ]
      ]

      probes.each do |servers|
        result = OpenapiImporter.from_text(document({ "/x" => get_operation }, servers: servers))

        assert_nil result.base_url, servers.inspect
        assert_equal [ "The first server URL includes a user name or password; it was not used." ], result.warnings
        assert_not_includes result.to_json, "SECRETPW"
      end
    end

    test "unquoted YAML dates import, non-finite numbers are dropped and a non-string $ref is not a reference" do
      yaml = <<~YAML
        openapi: 3.0.0
        info: { title: t, version: 1, x-released: 2020-01-01 }
        paths:
          /x:
            get:
              operationId: x
              parameters:
                - name: since
                  in: query
                  schema: { type: string, example: 2020-01-01, maximum: .inf, minimum: 1 }
                - name: odd
                  in: query
                  schema: { type: string, $ref: 5 }
              responses: {}
      YAML

      result = OpenapiImporter.from_text(yaml)
      query = result.operations.sole.input_schema.dig("properties", "query", "properties")

      assert_equal({ "type" => "string", "example" => "2020-01-01", "minimum" => 1 }, query["since"])
      assert_equal({ "type" => "string" }, query["odd"])
      assert(result.warnings.any? { |w| w.include?("maximum") && w.include?("finite") })
      assert_saves(result.operations.sole)
    end

    test "refuses a document over 2 MB" do
      message = import_error { OpenapiImporter.from_text("{" + (" " * 2.megabytes) + "}") }

      assert_match(/2 MB/, message)
    end

    test "refuses YAML aliases" do
      bomb = <<~YAML
        openapi: 3.0.0
        a: &a ["x", "x", "x", "x", "x", "x", "x", "x", "x"]
        b: &b [*a, *a, *a, *a, *a, *a, *a, *a, *a]
        c: &c [*b, *b, *b, *b, *b, *b, *b, *b, *b]
        paths: {}
      YAML

      assert_match(/alias/i, import_error { OpenapiImporter.from_text(bomb) })
    end

    test "refuses malformed, unsupported or oversized documents with a clear message" do
      assert_match(/not valid JSON or YAML/, import_error { OpenapiImporter.from_text("{\"openapi\": ") })
      assert_match(/not valid JSON or YAML/, import_error { OpenapiImporter.from_text("openapi: [1, 2") })
      assert_match(/OpenAPI 3\.0 and 3\.1/, import_error { OpenapiImporter.from_text({ "swagger" => "2.0" }.to_json) })
      assert_match(/OpenAPI 3\.0 and 3\.1/, import_error { OpenapiImporter.from_text("just a string") })
      assert_match(/nests too deeply/, import_error { OpenapiImporter.from_text(("[" * 5_000) + ("]" * 5_000)) })
      assert_match(/nests too deeply/, import_error { OpenapiImporter.from_text(("- " * 5_000) + "x") })
      assert_match(/YAML type/, import_error { OpenapiImporter.from_text("openapi: 3.0.0\nx: !ruby/object:Object {}\n") })

      many = (1..501).to_h { |i| [ "/r#{i}", get_operation ] }
      assert_match(/501 operations.*500/, import_error { OpenapiImporter.from_text(document(many)) })
    end

    test "refuses a remote $ref" do
      paths = { "/x" => { "get" => { "parameters" => [ { "$ref" => "https://evil.example/params.json#/limit" } ],
                                     "responses" => {} } } }

      message = import_error { OpenapiImporter.from_text(document(paths)) }

      assert_match(%r{https://evil\.example/params\.json#/limit}, message)
      assert_match(/inside the document/, message)
    end

    test "an http server URL becomes a warning" do
      result = OpenapiImporter.from_text(document({ "/x" => get_operation }, servers: [ { "url" => "http://api.example.com/v2" } ]))

      assert_nil result.base_url
      assert_equal [ "The first server URL is not an https URL; enter the base URL yourself." ], result.warnings
    end

    test "server variables and a relative server URL" do
      servers = [ { "url" => "https://{region}.example.com/{version}",
                    "variables" => { "region" => { "default" => "eu" }, "version" => { "default" => "v3" } } } ]
      assert_equal "https://eu.example.com/v3", OpenapiImporter.from_text(document({ "/x" => get_operation }, servers: servers)).base_url

      relative = OpenapiImporter.from_text(document({ "/x" => get_operation }, servers: [ { "url" => "/api" } ]))
      assert_nil relative.base_url
      assert_includes relative.warnings, "The first server URL is not an https URL; enter the base URL yourself."
    end

    test "names are snake_case, unique and fall back to method and path" do
      paths = {
        "/a" => get_operation("operationId" => "Get-Thing.ByID"),
        "/b" => get_operation("operationId" => "get_thing_by_id"),
        "/c" => get_operation("operationId" => "getThingByID"),
        "/v1/{org-name}/items" => get_operation,
        "/v1/{org}/items" => get_operation("operationId" => "9lives#{'x' * 80}")
      }
      result = OpenapiImporter.from_text(document(paths))

      assert_equal %w[get_thing_by_id get_thing_by_id_2 get_thing_by_id_3], result.operations.first(3).map(&:name)
      long = result.operations.last
      assert_match ApiOperation::NAME_FORMAT, long.name
      assert_equal "/v1/{org}/items", long.path
      assert(result.warnings.any? { |w| w.include?("GET /v1/{org-name}/items") })
      result.operations.each { |draft| assert_saves(draft) }
    end

    test "path placeholders become required string path properties" do
      result = OpenapiImporter.from_text(document({ "/things/{id}/parts/{part}" => get_operation(
        "operationId" => "part", "parameters" => [ { "name" => "part", "in" => "path", "required" => true } ]
      ) }))
      path = result.operations.first.input_schema.dig("properties", "path")

      assert_equal({ "type" => "string" }, path.dig("properties", "id"))
      assert_equal({ "type" => "string" }, path.dig("properties", "part"))
      assert_equal %w[id part], path["required"].sort
      assert_saves(result.operations.first)
    end

    test "descriptions are truncated plain strings and too-large schemas are skipped" do
      huge = { "type" => "object", "properties" => (1..3_000).to_h { |i| [ "field_#{i}", { "type" => "string" } ] } }
      paths = {
        "/small" => get_operation("operationId" => "small", "description" => "<script>#{'d' * 5_000}",
                                  "summary" => { "nested" => "object" }),
        "/huge" => { "post" => { "operationId" => "huge", "responses" => {},
                                 "requestBody" => { "content" => { "application/json" => { "schema" => huge } } } } }
      }
      result = OpenapiImporter.from_text(document(paths))

      small = result.operations.sole
      assert_equal 2_000, small.description.length
      assert small.description.start_with?("<script>")
      assert_nil small.summary
      assert(result.warnings.any? { |w| w.include?("POST /huge") })
    end

    test "fetches a spec over SafeHttp and refuses a private address" do
      resolve_hosts_publicly!
      stub_request(:get, "https://specs.example.com/openapi.json")
        .with(headers: { "Accept-Encoding" => "identity" })
        .to_return(status: 200, body: file_fixture("openapi/petstore.json").read)

      result = OpenapiImporter.from_url("https://specs.example.com/openapi.json")
      assert_equal 5, result.operations.size

      assert_match(/private/, import_error { OpenapiImporter.from_url("https://10.0.0.5/openapi.json") })
      assert_match(/https/, import_error { OpenapiImporter.from_url("http://specs.example.com/openapi.json") })
      assert_match(/internal/, import_error { OpenapiImporter.from_url("https://localhost/openapi.json") })
    end

    test "a fetched spec does not follow redirects and is capped" do
      resolve_hosts_publicly!
      stub_request(:get, "https://specs.example.com/moved").to_return(status: 302, headers: { "Location" => "https://10.0.0.5/" })
      stub_request(:get, "https://specs.example.com/big").to_return(status: 200, body: "x" * (2.megabytes + 1))
      stub_request(:get, "https://specs.example.com/missing").to_return(status: 404)
      stub_request(:get, "https://specs.example.com/slow").to_timeout

      assert_match(/302/, import_error { OpenapiImporter.from_url("https://specs.example.com/moved") })
      assert_match(/2 MB/, import_error { OpenapiImporter.from_url("https://specs.example.com/big") })
      assert_match(/404/, import_error { OpenapiImporter.from_url("https://specs.example.com/missing") })
      assert_match(/could not be fetched/, import_error { OpenapiImporter.from_url("https://specs.example.com/slow") })
    end

    SCHEMES = {
      "bearerAuth" => { "type" => "http", "scheme" => "Bearer" },
      "keyHeader" => { "type" => "apiKey", "in" => "header", "name" => "X-Api-Key" },
      "keyQuery" => { "type" => "apiKey", "in" => "query", "name" => "api_key" },
      "basicAuth" => { "type" => "http", "scheme" => "basic" },
      "oauth" => { "type" => "oauth2", "flows" => {} },
      "oidc" => { "type" => "openIdConnect", "openIdConnectUrl" => "https://x.example.com/.well-known" },
      "cookieKey" => { "type" => "apiKey", "in" => "cookie", "name" => "sid" }
    }.freeze

    test "suggests authentication from the security schemes without any credential value" do
      result = OpenapiImporter.from_text(document({ "/x" => get_operation }, components: { "securitySchemes" => SCHEMES }))

      assert_equal [ { auth_type: "bearer", header_name: nil, query_param: nil },
                     { auth_type: "api_key_header", header_name: "X-Api-Key", query_param: nil },
                     { auth_type: "api_key_query", header_name: nil, query_param: "api_key" },
                     { auth_type: "basic", header_name: nil, query_param: nil } ], result.auth_suggestions
      assert(result.warnings.any? { |w| w.include?("oauth") && w.include?("no OAuth flow") })
      assert(result.warnings.none? { |w| w.include?("not supported yet") && w.include?("oauth") })
      assert(result.warnings.any? { |w| w.include?("Set the sign-in URLs of oidc by hand.") })
      assert(result.warnings.none? { |w| w.include?("oidc") && w.include?("not supported yet") })
      assert(result.warnings.any? { |w| w.include?("cookieKey") })
      assert_equal [ "bearer", "api_key_header", "api_key_query", "basic" ], result.as_json["auth_suggestions"].pluck("auth_type")
    end

    test "a scheme with an unusable header or parameter name is skipped with a warning" do
      schemes = { "bad" => { "type" => "apiKey", "in" => "header", "name" => "X Bad\nName" },
                  "host" => { "type" => "apiKey", "in" => "header", "name" => "Host" } }

      result = OpenapiImporter.from_text(document({ "/x" => get_operation }, components: { "securitySchemes" => schemes }))

      assert_empty result.auth_suggestions
      assert_equal 2, result.warnings.count { |w| w.include?("can't carry") || w.include?("not a usable") }
    end

    test "lists https servers, at most ten, and drops http, private and credentialed ones with a warning" do
      resolve_hosts_publicly!
      servers = [ { "url" => "https://api.example.com/v1" }, { "url" => "http://plain.example.com" },
                  { "url" => "https://10.0.0.5" }, { "url" => "https://user:SECRETPW@creds.example.com" },
                  { "url" => "https://eu.example.com/v1" }, { "url" => "/relative" } ]

      result = OpenapiImporter.from_text(document({ "/x" => get_operation }, servers: servers))

      assert_equal [ "https://api.example.com/v1", "https://eu.example.com/v1" ], result.servers
      assert_equal "https://api.example.com/v1", result.base_url
      assert(result.warnings.any? { |w| w.include?("10.0.0.5") && w.include?("private") })
      assert(result.warnings.any? { |w| w.include?("plain.example.com") })
      assert_not_includes result.to_json, "SECRETPW"
      assert_equal result.servers, result.as_json["servers"]
    end

    test "caps the server list at ten" do
      resolve_hosts_publicly!
      servers = (1..15).map { |i| { "url" => "https://s#{i}.example.com" } }

      assert_equal 10, OpenapiImporter.from_text(document({ "/x" => get_operation }, servers: servers)).servers.size
    end

    test "a document without servers or schemes has empty lists" do
      result = OpenapiImporter.from_text(document({ "/x" => get_operation }, servers: []))

      assert_empty result.servers
      assert_empty result.auth_suggestions
    end

    test "each draft carries its first tag and a response hint" do
      paths = {
        "/a" => get_operation("tags" => [ "pets", "other" ], "responses" => { "200" => { "content" => { "application/json" => {} } } }),
        "/b" => get_operation("responses" => { "200" => { "content" => { "text/csv" => {} } } }),
        "/c" => get_operation("tags" => [ "  " ], "responses" => { "204" => { "description" => "none" } }),
        "/d" => get_operation("responses" => { "default" => { "content" => { "application/problem+json" => {} } } })
      }

      drafts = OpenapiImporter.from_text(document(paths)).operations.index_by(&:path)

      assert_equal [ "pets", "json" ], [ drafts["/a"].tag, drafts["/a"].response_hint ]
      assert_equal [ nil, "text" ], [ drafts["/b"].tag, drafts["/b"].response_hint ]
      assert_equal [ nil, nil ], [ drafts["/c"].tag, drafts["/c"].response_hint ]
      assert_nil drafts["/d"].response_hint
      assert_equal %w[tag response_hint], drafts["/a"].as_json.keys.last(2)
    end

    test "a response hint looks at a bounded number of responses and media types, however big they are" do
      media = (1..40_000).to_h { |i| [ "x/y#{i}", {} ] }
      shared = { "description" => "big", "content" => media }
      paths = (1..499).to_h { |i| [ "/p#{i}", get_operation("responses" => { "200" => { "$ref" => "#/components/responses/Big" } }) ] }
      paths["/many"] = get_operation("responses" => (1..40_000).to_h { |i| [ (1000 + i).to_s, { "description" => "r" } ] })
      text = document(paths, components: { "responses" => { "Big" => shared } })

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      result = OpenapiImporter.from_text(text)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      assert_equal 500, result.operations.size
      assert_operator elapsed, :<, 1.5, "took #{elapsed.round(1)} s"
    end

    test "a server URL with a huge variable default and many placeholders is dropped with a warning, not expanded" do
      template = "https://x.example.com/#{'{v}' * 5_000}"
      servers = Array.new(49) { { "url" => template, "variables" => { "v" => { "default" => "a" * 10_000 } } } }
      text = document({ "/x" => get_operation }, servers: servers)

      result = OpenapiImporter.from_text(text)

      assert_empty result.servers
      assert_nil result.base_url
      assert(result.warnings.any? { |w| w.include?("too long or has too many variables") })
    end

    test "a server URL that expands past the cap is dropped even with few placeholders" do
      servers = [ { "url" => "https://{v}.example.com", "variables" => { "v" => { "default" => "a" * 5_000 } } } ]

      result = OpenapiImporter.from_text(document({ "/x" => get_operation }, servers: servers))

      assert_empty result.servers
      assert(result.warnings.any? { |w| w.include?("too long") })
    end

    test "a regexp timeout while vetting a server URL makes it unusable, not an error" do
      Regexp.stubs(:timeout).returns(nil)
      URI.stubs(:parse).raises(Regexp::TimeoutError)

      assert_equal [ nil, :scheme ], ImportResult.vet_server("https://api.example.com")
    end

    test "a trailing dot does not get a blocked host past the check" do
      resolve_hosts_publicly!
      servers = [ { "url" => "https://metadata.google.internal./v1" }, { "url" => "https://localhost./v1" }, { "url" => "https://api.example.com/v1" } ]

      assert_equal [ "https://api.example.com/v1" ], OpenapiImporter.from_text(document({ "/x" => get_operation }, servers: servers)).servers
    end

    test "tags lose bidi and other format characters" do
      paths = { "/a" => get_operation("tags" => [ "pe\u202Ets\u200B" ]) }

      assert_equal "pets", OpenapiImporter.from_text(document(paths)).operations.sole.tag.delete(" ")
    end

    def oauth_document(schemes, paths = { "/x" => get_operation })
      OpenapiImporter.from_text(document(paths, components: { "securitySchemes" => schemes }))
    end

    test "an oauth2 authorizationCode scheme suggests oauth2 with its URLs and scopes" do
      scheme = { "type" => "oauth2", "flows" => { "authorizationCode" => {
        "authorizationUrl" => "https://auth.example.com/authorize", "tokenUrl" => "https://auth.example.com/token",
        "scopes" => { "read:items" => "Read", "write:items" => "Write", "bad scope" => "Spaced" }
      } } }

      result = oauth_document("oauth" => scheme)

      assert_equal [ { auth_type: "oauth2", header_name: nil, query_param: nil,
                       oauth2: { flow: "authorization_code", token_url: "https://auth.example.com/token",
                                 authorization_url: "https://auth.example.com/authorize", scopes: %w[read:items write:items] } } ],
                   result.auth_suggestions
      assert_equal "oauth2", result.as_json["auth_suggestions"].sole["auth_type"]
    end

    test "clientCredentials suggests the client credentials flow" do
      scheme = { "type" => "oauth2", "flows" => { "clientCredentials" => { "tokenUrl" => "https://auth.example.com/token", "scopes" => {} },
                                                  "implicit" => { "authorizationUrl" => "https://auth.example.com/a", "scopes" => {} },
                                                  "password" => { "tokenUrl" => "https://auth.example.com/t", "scopes" => {} } } }

      result = oauth_document("oauth" => scheme)

      assert_equal [ { flow: "client_credentials", token_url: "https://auth.example.com/token", authorization_url: nil, scopes: [] } ],
                   result.auth_suggestions.pluck(:oauth2)
      assert(result.warnings.any? { |w| w.include?("implicit") && w.include?("not supported") })
      assert(result.warnings.any? { |w| w.include?("password") && w.include?("not supported") })
    end

    test "an oauth2 scheme lists at most 50 scopes" do
      scopes = (1..80).to_h { |i| [ "scope#{i}", "s" ] }
      scheme = { "type" => "oauth2", "flows" => { "clientCredentials" => { "tokenUrl" => "https://auth.example.com/token", "scopes" => scopes } } }

      assert_equal 50, oauth_document("oauth" => scheme).auth_suggestions.sole.dig(:oauth2, :scopes).size
    end

    test "an oauth2 token URL on a private host is noted, not suggested" do
      scheme = { "type" => "oauth2", "flows" => { "clientCredentials" => { "tokenUrl" => "https://127.0.0.1/token", "scopes" => {} } } }

      result = oauth_document("oauth" => scheme)

      assert_empty result.auth_suggestions
      assert(result.warnings.any? { |w| w.include?("oauth") && w.include?("token URL") })
    end

    test "openIdConnect discovery fills the URLs" do
      resolve_hosts_publicly!
      stub_request(:get, "https://id.example.com/.well-known/openid-configuration")
        .to_return(status: 200, body: { "authorization_endpoint" => "https://id.example.com/authorize",
                                        "token_endpoint" => "https://id.example.com/token",
                                        "scopes_supported" => %w[openid profile] }.to_json)

      result = oauth_document("oidc" => { "type" => "openIdConnect",
                                          "openIdConnectUrl" => "https://id.example.com/.well-known/openid-configuration" })

      assert_equal [ { flow: "authorization_code", token_url: "https://id.example.com/token",
                       authorization_url: "https://id.example.com/authorize", scopes: %w[openid profile] } ],
                   result.auth_suggestions.pluck(:oauth2)
      assert(result.warnings.none? { |w| w.include?("not supported yet") })
    end

    test "a failing discovery leaves a note" do
      resolve_hosts_publicly!
      stub_request(:get, "https://id.example.com/missing").to_return(status: 404)
      stub_request(:get, "https://id.example.com/moved").to_return(status: 302, headers: { "Location" => "https://10.0.0.5/" })
      schemes = { "gone" => { "type" => "openIdConnect", "openIdConnectUrl" => "https://id.example.com/missing" },
                  "moved" => { "type" => "openIdConnect", "openIdConnectUrl" => "https://id.example.com/moved" },
                  "private" => { "type" => "openIdConnect", "openIdConnectUrl" => "https://10.0.0.5/.well-known" } }

      result = oauth_document(schemes)

      assert_empty result.auth_suggestions
      %w[gone moved private].each { |name| assert_includes result.warnings, "Set the sign-in URLs of #{name} by hand." }
    end

    test "the same discovery URL spends the discovery cap once" do
      resolve_hosts_publicly!
      stub_request(:get, "https://id.example.com/missing").to_return(status: 404)
      stub_request(:get, "https://id.example.com/ok").to_return(status: 200, body: { "authorization_endpoint" => "https://id.example.com/a",
                                                                                   "token_endpoint" => "https://id.example.com/t" }.to_json)
      schemes = %w[a b c].to_h { |n| [ n, { "type" => "openIdConnect", "openIdConnectUrl" => "https://id.example.com/missing" } ] }
      schemes["d"] = { "type" => "openIdConnect", "openIdConnectUrl" => "https://id.example.com/ok" }

      result = oauth_document(schemes)

      assert_equal 1, result.auth_suggestions.size
      assert_requested(:get, "https://id.example.com/missing", times: 1)
    end

    test "a discovery document with a private endpoint is not suggested" do
      resolve_hosts_publicly!
      stub_request(:get, "https://id.example.com/d").to_return(status: 200, body: { "authorization_endpoint" => "https://id.example.com/a",
                                                                                   "token_endpoint" => "https://10.0.0.5/token" }.to_json)

      result = oauth_document("oidc" => { "type" => "openIdConnect", "openIdConnectUrl" => "https://id.example.com/d" })

      assert_empty result.auth_suggestions
      assert_includes result.warnings, "Set the sign-in URLs of oidc by hand."
    end

    def list_operation(query: [], schema: nil, headers: nil, method: "get")
      response = { "description" => "ok" }
      response["content"] = { "application/json" => { "schema" => schema } } if schema
      response["headers"] = headers if headers
      { method => { "parameters" => query.map { |name| { "name" => name, "in" => "query", "schema" => { "type" => "string" } } },
                    "responses" => { "200" => response } } }
    end

    def pagination_of(**)
      OpenapiImporter.from_text(document({ "/things" => list_operation(**) })).operations.sole.pagination
    end

    test "cursor, page, offset and Link conventions suggest pagination" do
      object = ->(*props) { { "type" => "object", "properties" => props.to_h { |name| [ name, { "type" => "string" } ] } } }

      assert_equal({ "kind" => "cursor", "cursor_param" => "after", "next_cursor_path" => "nextCursor" },
                   pagination_of(query: %w[after], schema: object.call("nextCursor")))
      assert_equal({ "kind" => "page", "page_param" => "page", "size_param" => "per_page", "size" => 100 },
                   pagination_of(query: %w[page per_page]))
      assert_equal({ "kind" => "page", "page_param" => "page" }, pagination_of(query: %w[page]))
      assert_equal({ "kind" => "offset", "offset_param" => "offset", "limit_param" => "limit", "limit" => 100 },
                   pagination_of(query: %w[offset limit]))
      assert_equal({ "kind" => "link_header" }, pagination_of(headers: { "Link" => { "schema" => { "type" => "string" } } }))
      assert_nil pagination_of(query: %w[after])
      assert_nil pagination_of(query: %w[limit])
      assert_nil pagination_of
    end

    test "items_path is the response's array property" do
      schema = { "type" => "object", "properties" => { "total" => { "type" => "integer" }, "data" => { "type" => "array", "items" => {} },
                                                       "next_cursor" => { "type" => "string" } } }

      assert_equal({ "kind" => "cursor", "cursor_param" => "cursor", "next_cursor_path" => "next_cursor", "items_path" => "data" },
                   pagination_of(query: %w[cursor], schema: schema))
      assert_equal({ "kind" => "page", "page_param" => "page", "items_path" => "data" }, pagination_of(query: %w[page], schema: schema))
      assert_equal({ "kind" => "page", "page_param" => "page" },
                   pagination_of(query: %w[page], schema: { "type" => "array", "items" => {} }))
    end

    test "every pagination suggestion passes the pagination rules" do
      schema = { "type" => "object", "properties" => { "bad name" => { "type" => "array" }, "nextCursor" => { "type" => "string" } } }

      suggestion = pagination_of(query: %w[cursor], schema: schema)

      assert_equal({ "kind" => "cursor", "cursor_param" => "cursor", "next_cursor_path" => "nextCursor" }, suggestion)
      assert_empty Packages::PaginationRules.errors(suggestion, effect: "read")
    end

    test "a POST never gets a pagination suggestion" do
      result = OpenapiImporter.from_text(document({ "/search" => list_operation(query: %w[page per_page], method: "post") }))

      assert_equal "POST", result.operations.sole.http_method
      assert_nil result.operations.sole.pagination
    end
  end
end
