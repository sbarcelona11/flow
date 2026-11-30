# frozen_string_literal: true

module Templates
  # A template as data: the parsed `template.yaml` plus the files next to it.
  # Built from the catalog mirror (Templates::CatalogSync) and from an export
  # (Templates::Exporter); read by the validator and the installer.
  class Package
    FORMAT_VERSION = 1
    FORMAT_VERSIONS = [ 1, 2 ].freeze
    SCHEMA_PATHS = {
      1 => Rails.root.join("config/templates/template.v1.json"),
      2 => Rails.root.join("config/templates/template.v2.json")
    }.freeze

    KINDS = %w[project workflow board agent skill api module connector].freeze
    DEFINITION_FILE = "template.yaml"
    README_FILE = "README.md"
    SETUP_FILE = "SETUP.md"

    attr_reader :definition, :files

    # @param definition [Hash] the parsed template.yaml, string keys
    # @param files [Hash{String => String}] package-relative path → raw bytes
    def initialize(definition:, files: {})
      @definition = definition.deep_stringify_keys
      @files = files.transform_keys(&:to_s)
    end

    # An unknown version gets v1's schema, whose `format_version` const then refuses it.
    def self.schema_for(version)
      @schemas ||= {}
      key = SCHEMA_PATHS.key?(version) ? version : FORMAT_VERSION
      @schemas[key] ||= JSONSchemer.schema(JSON.parse(SCHEMA_PATHS.fetch(key).read))
    end

    def self.installable_format?(value) = FORMAT_VERSIONS.include?(value)

    # @param yaml [String] the template.yaml text
    # @raise [Psych::Exception] on malformed YAML; aliases and non-plain types are refused
    def self.parse_definition(yaml)
      parsed = YAML.safe_load(yaml, permitted_classes: [], aliases: false)
      raise Psych::SyntaxError.new(DEFINITION_FILE, 0, 0, 0, "is not a mapping", "") unless parsed.is_a?(Hash)

      parsed
    end

    # Loads a package from an unpacked template directory (a checkout of the
    # templates repository, or a test fixture). Symlinks are not followed.
    def self.from_directory(dir)
      dir = Pathname(dir)
      files = Dir.glob("**/*", File::FNM_DOTMATCH, base: dir).each_with_object({}) do |relative, acc|
        path = dir.join(relative)
        next if path.symlink? || !path.file? || relative == DEFINITION_FILE

        acc[relative] = path.binread
      end
      new(definition: parse_definition(dir.join(DEFINITION_FILE).read), files: files)
    end

    NAME_FORMAT = /\A[a-z0-9]+(-[a-z0-9]+)*\z/

    def namespace = definition["namespace"]
    def slug = definition["slug"]
    # The catalog identity: two publishers may each have a "code-reviewer-agent".
    def identifier = "#{namespace}/#{slug}"
    def version = definition["version"]
    def name = definition["name"]

    def format_version
      value = definition["format_version"]
      value.is_a?(Integer) ? value : nil
    end

    def section(key) = Array(definition[key])

    def board = definition["board"]

    # Derived, not declared: the sections present decide what the template is,
    # most encompassing first. An agent template may bring skills and servers
    # along; an api template is REST connectors (with the modules built on them),
    # a module template is modules only, and a connector template is MCP servers
    # and tools only.
    def kind
      if board && section("workflows").any? then "project"
      elsif section("workflows").any? then "workflow"
      elsif board then "board"
      elsif section("agents").any? then "agent"
      elsif section("skills").any? then "skill"
      elsif section("api_connectors").any? then "api"
      elsif section("modules").any? then "module"
      else "connector"
      end
    end

    RESOURCE_SECTIONS = %w[board agents skills api_connectors modules mcp_servers tools assets workflows].freeze

    def empty? = RESOURCE_SECTIONS.none? { |key| definition[key].present? }

    def api_connectors = section("api_connectors")
    def modules = section("modules")

    # `requires.packages`, normalised: the exact versions this package needs.
    def dependencies
      Array(requires["packages"]).map do |entry|
        { ref: entry["ref"], digest: entry["digest"], source: entry["source"] }
      end
    end

    # The manifest a `modules` entry points at, parsed and validated as a module
    # manifest (every Modules::Manifest hardening applies).
    # @raise [Modules::Manifest::Invalid] when the file is missing or the manifest is refused
    def module_manifest(entry)
      bytes = file(entry["path"]) or raise Modules::Manifest::Invalid, "#{entry['path']} is missing from the package."
      Modules::Manifest.parse(bytes)
    end

    def inputs = section("inputs")
    def requires = definition["requires"] || {}
    def secrets = Array(requires["secrets"])
    def variables = section("variables")
    def config_item_names = (variables.pluck("name") + secrets.pluck("name")).uniq

    def readme = file(README_FILE)&.dup&.force_encoding(Encoding::UTF_8)
    def setup_markdown = file(SETUP_FILE)&.dup&.force_encoding(Encoding::UTF_8)

    def file(path) = files[path.to_s]

    def sha256(path) = Digest::SHA256.hexdigest(file(path).to_s)

    # Identity of what a person reviewed: definition + every file. Two packages
    # with the same digest install the same thing.
    # Keys are sorted recursively because jsonb does not keep key order, so the
    # mirrored copy must hash the same as the package it was built from.
    def digest
      payload = [ canonical(definition), files.sort.map { |path, bytes| [ path, Digest::SHA256.hexdigest(bytes) ] } ]
      Digest::SHA256.hexdigest(payload.to_json)
    end

    private

    def canonical(node)
      case node
      when Hash then node.sort_by { |key, _| key.to_s }.map { |key, value| [ key.to_s, canonical(value) ] }
      when Array then node.map { |value| canonical(value) }
      else node
      end
    end
  end
end
