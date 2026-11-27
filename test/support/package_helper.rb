# frozen_string_literal: true

# Small packages with REST connectors, recorded as package versions, for the resolver, planner and installer tests.
module PackageHelper
  def api_package(slug, namespace: "acme", version: 1, requires: [], connector: "#{slug.tr('-', ' ').capitalize} API",
                  host: "api.example.com", secret: nil, modules: {}, extra: {})
    definition = {
      "format_version" => 1, "namespace" => namespace, "slug" => slug, "version" => version, "name" => slug.capitalize,
      "requires" => { "packages" => requires.map { |dependency| package_requirement(*dependency) },
                      "secrets" => secret ? [ { "name" => secret } ] : [] },
      "api_connectors" => [ {
        "key" => slug.tr("-", "_"), "name" => connector, "base_url" => "https://#{host}/v1",
        "auth_type" => secret ? "bearer" : "none", "auth_config" => secret ? { "config_item_name" => secret } : {},
        "operations" => [
          { "name" => "list_items", "http_method" => "GET", "path" => "/items", "effect" => "read",
            "input_schema" => { "type" => "object", "properties" => { "query" => { "type" => "object", "properties" => { "limit" => { "type" => "integer" } } } } } },
          { "name" => "create_item", "http_method" => "POST", "path" => "/items", "effect" => "write",
            "input_schema" => { "type" => "object" } }
        ]
      } ]
    }.merge(extra)
    files = modules.transform_values { |manifest| JSON.generate(manifest) }
    definition["modules"] = modules.map do |path, manifest|
      { "kind" => manifest["kind"], "ref" => "#{manifest['namespace']}/#{manifest['slug']}@#{manifest['version']}", "path" => path,
        "sha256" => Digest::SHA256.hexdigest(files[path]) }
    end
    Templates::Package.new(definition: definition, files: files)
  end

  # [package or ref, digest, source]
  def package_requirement(package, digest = nil, source = nil)
    ref = package.is_a?(Templates::Package) ? "#{package.identifier}@#{package.version}" : package
    { "ref" => ref, "digest" => digest || package.digest, "source" => source }.compact
  end

  def record_version(package, company: nil, publisher: nil, source_project: nil)
    PackageVersion.create!(
      namespace: package.namespace, slug: package.slug, version: package.version, kind: package.kind, name: package.name,
      definition: package.definition, files: CatalogTemplate.serialize_files(package), package_digest: package.digest,
      commit_sha: company ? nil : SecureRandom.hex(20), company: company, published_by: publisher, source_project: source_project
    )
  end

  def company_package(slug, version:, label: "Lookup")
    manifest = block_manifest(@company.slug, "lookup", connection: "#{slug.capitalize} API", operation: "list_items").merge("label" => label)
    record_version(api_package(slug, namespace: @company.slug, version: version, modules: { "modules/block/lookup@1.json" => manifest }), company: @company)
  end

  def install!(version, project: @project)
    TemplateInstall.create!(project: project, package_version: version, namespace: version.namespace, slug: version.slug, version: version.version,
                            package_digest: version.package_digest, idempotency_key: SecureRandom.uuid, installed_by: @user)
  end

  def block_manifest(namespace, slug, connection:, operation:, version: 1, out: "items", type: "aixle/string@1")
    { "kind" => "block", "format_version" => 1, "namespace" => namespace, "slug" => slug, "version" => version,
      "label" => slug.tr("-", " ").capitalize, "executor" => "action", "ports" => { "in" => {}, "out" => { out => type } },
      "effect" => "read", "uses" => { "transport" => "rest", "connection" => connection, "operation" => operation } }
  end

  def type_manifest(namespace, slug, version: 1)
    { "kind" => "type", "format_version" => 1, "namespace" => namespace, "slug" => slug, "version" => version,
      "label" => slug.capitalize, "schema" => { "type" => "object", "properties" => { "id" => { "type" => "string" } } } }
  end
end

ActiveSupport::TestCase.include(PackageHelper)
