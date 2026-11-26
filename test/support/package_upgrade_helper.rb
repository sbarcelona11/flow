# frozen_string_literal: true

# A small REST package, "acme/px-api", at any version, for the upgrade tests: one connector ("Px API") with list and create
# operations, and a list block. Every part can be replaced to build the version an upgrade moves to.
module PackageUpgradeHelper
  CONNECTOR = "Px API"

  def operations(**overrides)
    { "list_items" => { "name" => "list_items", "http_method" => "GET", "path" => "/items", "effect" => "read",
                        "input_schema" => { "type" => "object", "properties" => { "query" => { "type" => "object" } } } },
      "create_item" => { "name" => "create_item", "http_method" => "POST", "path" => "/items", "effect" => "write",
                         "input_schema" => { "type" => "object" } } }.merge(overrides.stringify_keys).values.compact
  end

  def connector(host: "api.example.com", ops: operations, secret: "PX_TOKEN", **extra)
    { "key" => "px", "name" => CONNECTOR, "base_url" => "https://#{host}/v1", "auth_type" => "bearer",
      "auth_config" => { "config_item_name" => secret }, "operations" => ops }.merge(extra.stringify_keys)
  end

  def list_block(version, **overrides)
    block_manifest("acme", "list-items", connection: CONNECTOR, operation: "list_items", version: version).merge(overrides.stringify_keys)
  end

  def px(version, connectors: [ connector ], blocks: [ list_block(version) ], secrets: %w[PX_TOKEN])
    modules = blocks.to_h { |manifest| [ "modules/block/#{manifest['slug']}@#{manifest['version']}.json", manifest ] }
    files = modules.transform_values { |manifest| JSON.generate(manifest) }
    definition = {
      "format_version" => 1, "namespace" => "acme", "slug" => "px-api", "version" => version, "name" => "Px",
      "requires" => { "packages" => [], "secrets" => secrets.map { |name| { "name" => name } } },
      "api_connectors" => connectors,
      "modules" => modules.map do |path, manifest|
        { "kind" => "block", "ref" => "acme/#{manifest['slug']}@#{manifest['version']}", "path" => path, "sha256" => Digest::SHA256.hexdigest(files[path]) }
      end
    }
    Templates::Package.new(definition: definition, files: files)
  end

  OAUTH_ITEMS = %w[PX_CLIENT_ID PX_CLIENT_SECRET].freeze

  def oauth_px_config(token_host: "auth.example.com", **overrides)
    { "flow" => "authorization_code", "token_url" => "https://#{token_host}/token", "authorization_url" => "https://#{token_host}/authorize",
      "scopes" => %w[read], "client_id_item" => "PX_CLIENT_ID", "client_secret_item" => "PX_CLIENT_SECRET" }.merge(overrides.stringify_keys)
  end

  def oauth_px(version, **config)
    px(version, connectors: [ connector(auth_type: "oauth2", auth_config: oauth_px_config(**config)) ], secrets: OAUTH_ITEMS)
  end

  # Installs the version into the project and approves everything it created, as the person of `session`.
  def install_px(version, project:, session:, bindings: { "PX_TOKEN" => { "value" => "token" } })
    reviewer = Authoring::Review.web_reviewer(user_session: session)
    result = Templates::Installer.new(package_version: version, user: session.user, target: { project: project },
                                      idempotency_key: SecureRandom.hex(4), reviewer: reviewer,
                                      secret_bindings: bindings).apply
    approve_all(result.created_records, project: project, session: session)
    result.install
  end

  def approve_all(records, project:, session:)
    Authoring::Review.approve!(records, user_session: session, project: project,
                                        expected_digests: records.to_h { |record| [ record, Authoring::Review.digest_for(record) ] })
  end
end
