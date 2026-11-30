# frozen_string_literal: true

require "rubygems/package"
require "zlib"

module Catalog
  # Lists the first-wave connector packages (catalog/templates/, docs/operations/first-wave-connectors.md) in a local
  # template catalog, so they can be opened and installed from the Templates page before they are in the templates
  # repository. Development and test only.
  #
  # It stands in for Templates::RepositoryClient and runs the real Templates::CatalogSync, so every package goes through
  # the sync's own validation and is recorded the way a repository commit would be. The sync mirrors a whole repository
  # and withdraws what a commit no longer holds, so the tree it is given also carries every package and publisher the
  # catalog already lists, rebuilt from their mirrored rows (same digest, so nothing about them changes). The commit id
  # is a digest of the tree: loading the same files again is a no-op. The next real sync replaces the local commit and
  # withdraws these packages again until the repository has them.
  class LocalFirstWave
    Refused = Class.new(StandardError)

    ROOT = Rails.root.join("catalog")
    NAMESPACES = %w[aixle-connectors aixle-pilots].freeze
    PUBLISHER_NAMES = { "aixle-connectors" => "Aixle connectors", "aixle-pilots" => "Aixle pilots" }.freeze
    PUBLISHERS = NAMESPACES.map do |namespace|
      { "name" => namespace, "display_name" => PUBLISHER_NAMES.fetch(namespace), "url" => "https://github.com/AixleHQ/flow-templates",
        "verified" => true, "owners" => [ "AixleHQ" ] }.freeze
    end.freeze

    def self.load!(env: Rails.env, root: ROOT, now: Time.current)
      raise Refused, "catalog:load_first_wave only runs in development and test, not in #{env}" unless env.local?

      Templates::CatalogSync.new(client: new(root: root), now: now).call
    end

    def initialize(root:)
      @root = Pathname(root)
    end

    def head_sha = @head_sha ||= Digest::SHA1.hexdigest(tree.sort.map { |path, bytes| [ path, Digest::SHA256.hexdigest(bytes) ] }.to_json)

    def tarball(sha)
      io = StringIO.new("".b)
      Zlib::GzipWriter.wrap(io) do |gzip|
        Gem::Package::TarWriter.new(gzip) do |tar|
          tree.sort.each { |path, bytes| tar.add_file_simple("local-catalog-#{sha}/#{path}", 0o644, bytes.bytesize) { |file| file.write(bytes) } }
        end
      end
      io.string
    end

    private

    def tree
      @tree ||= mirrored.merge(local).merge(Templates::NamespaceRegistry::FILE => registry.to_yaml)
    end

    def source_namespaces = @source_namespaces ||= CatalogSource.pluck(:namespace)

    def registry
      publishers = CatalogNamespace.where.not(name: source_namespaces + NAMESPACES).order(:name).map do |row|
        { "name" => row.name, "display_name" => row.display_name, "url" => row.url, "verified" => row.verified, "owners" => row.owners }.compact
      end
      publishers + PUBLISHERS.map(&:dup)
    end

    def mirrored
      CatalogTemplate.listed.where.not(namespace: source_namespaces + NAMESPACES).order(:namespace, :slug).each_with_object({}) do |row, files|
        package = row.to_package
        prefix = "#{Templates::CatalogSync::TEMPLATES_DIR}/#{row.namespace}/#{row.slug}"
        files["#{prefix}/#{Templates::Package::DEFINITION_FILE}"] = package.definition.to_yaml
        package.files.each { |path, bytes| files["#{prefix}/#{path}"] = bytes }
      end
    end

    def local
      NAMESPACES.each_with_object({}) do |namespace, files|
        base = @root.join(Templates::CatalogSync::TEMPLATES_DIR, namespace)
        Dir.glob("*/**/*", base: base).each do |relative|
          path = base.join(relative)
          files["#{Templates::CatalogSync::TEMPLATES_DIR}/#{namespace}/#{relative}"] = path.binread if path.file? && !path.symlink?
        end
      end
    end
  end
end
