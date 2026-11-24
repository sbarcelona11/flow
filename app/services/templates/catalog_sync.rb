# frozen_string_literal: true

module Templates
  # Mirrors the public templates repository into catalog_namespaces and
  # catalog_templates.
  #
  # One commit per run: resolve the branch head, download that commit's tarball,
  # read the publishers from namespaces.yaml, validate every
  # templates/<namespace>/<slug>/ with this installation's own schema, and
  # upsert. A template that fails validation — or sits under a namespace that is
  # not registered — is skipped and reported, never half-mirrored; one that
  # disappeared from the repository (or is listed in revoked.yaml) is marked
  # revoked rather than deleted, so the provenance of past installs stays
  # resolvable (design D18).
  #
  # Idempotent: a run at an already-mirrored commit changes nothing.
  class CatalogSync
    TEMPLATES_DIR = "templates"
    REVOKED_FILE = "revoked.yaml"
    MAX_TEMPLATE_BYTES = 5.megabytes
    REMOVED_REASON = "Removed from the templates repository."
    DEFAULT_REVOCATION_REASON = "Revoked by the maintainers."
    MAX_REASON_LENGTH = 1000

    # Raised before anything is written: a revocation list that can't be read must not lift the revocations it held.
    UnreadableRevocations = Class.new(StandardError)

    # One `revoked.yaml` entry. `version` nil means every version. A `version` or `kind` that can't be read widens the entry
    # (all versions, `revoked`) rather than letting a revocation fall through.
    Revocation = Struct.new(:version, :kind, :reason) do
      def applies_to?(number) = version.nil? || version == number
    end

    Result = Struct.new(:commit_sha, :upserted, :skipped, :revoked, :unchanged, keyword_init: true) do
      def to_s = "commit=#{commit_sha} upserted=#{upserted} skipped=#{skipped.size} revoked=#{revoked} unchanged=#{unchanged}"
    end

    def self.call(...) = new(...).call

    # templates/<namespace>/<slug>/<rest> → { "namespace/slug" => { rest => bytes } }
    def self.group_packages(tree)
      tree.each_with_object(Hash.new { |h, k| h[k] = {} }) do |(path, bytes), acc|
        dir, namespace, slug, rest = path.split("/", 4)
        next unless dir == TEMPLATES_DIR && namespace.present? && slug.present? && rest.present?

        acc["#{namespace}/#{slug}"][rest] = bytes
      end
    end

    def initialize(client: RepositoryClient.new, now: Time.current)
      @client = client
      @now = now
    end

    def call
      @source_namespaces = CatalogSource.pluck(:namespace)
      sha = @client.head_sha
      if mirrored?(sha)
        sweep_revoked
        return Result.new(commit_sha: sha, upserted: 0, skipped: [], revoked: 0, unchanged: true)
      end

      tree = Tarball.extract(@client.tarball(sha))
      registry = NamespaceRegistry.parse(tree[NamespaceRegistry::FILE])
      revocations = parse_revocations(tree[REVOKED_FILE])
      packages = self.class.group_packages(tree)
      skipped = registry.errors.map { |error| { identifier: NamespaceRegistry::FILE, reason: error } }
      upserted = 0
      revoked = 0

      CatalogTemplate.transaction do
        sync_namespaces(registry, skipped)
        packages.each do |identifier, files|
          package = build_package(identifier, files, registry, skipped) or next
          next unless record_version(package, sha, revocations[identifier], skipped)

          upsert(package, sha, revocations[identifier])
          upserted += 1
        end
        revoked = revoke_missing(present: packages.keys, revocations: revocations)
        revoke_versions(present: packages.keys, revocations: revocations)
      end
      sweep_revoked
      Result.new(commit_sha: sha, upserted: upserted, skipped: skipped, revoked: revoked, unchanged: false)
    end

    private

    # Every revoked version, public or private, on every hourly run: the sweep is idempotent, so one that was lost or
    # failed runs again within the hour instead of never.
    def sweep_revoked
      PackageVersion.where(revocation_kind: "revoked").order(:id).pluck(:id).each_slice(Packages::RevocationSweepJob::MAX_IDS) do |ids|
        Packages::RevocationSweepJob.perform_later(ids)
      end
    end

    def mirrored?(sha)
      own = CatalogTemplate.where.not(namespace: @source_namespaces)
      own.exists? && own.listed.where.not(commit_sha: sha).none? && own.exists?(commit_sha: sha)
    end

    def sync_namespaces(registry, skipped)
      registry.entries.each_value do |entry|
        if source_owned?(entry.name)
          skip(skipped, NamespaceRegistry::FILE, source_reason(entry.name))
          next
        end
        row = CatalogNamespace.find_or_initialize_by(name: entry.name)
        row.update!(display_name: entry.display_name, url: entry.url, verified: entry.verified,
                    owners: entry.owners, synced_at: @now)
      end
      CatalogNamespace.where.not(name: registry.names + @source_namespaces).delete_all
    end

    def build_package(identifier, files, registry, skipped)
      namespace, slug = identifier.split("/", 2)
      return skip(skipped, identifier, source_reason(namespace)) if source_owned?(namespace)
      return skip(skipped, identifier, "namespace #{namespace} is not registered in #{NamespaceRegistry::FILE}") unless registry[namespace]

      yaml = files.delete(Package::DEFINITION_FILE)
      return skip(skipped, identifier, "no #{Package::DEFINITION_FILE}") unless yaml
      return skip(skipped, identifier, "larger than #{MAX_TEMPLATE_BYTES} bytes") if files.values.sum(&:bytesize) > MAX_TEMPLATE_BYTES

      package = Package.new(definition: Package.parse_definition(yaml.force_encoding(Encoding::UTF_8)), files: files)
      if package.namespace != namespace || package.slug != slug
        return skip(skipped, identifier, "directory does not match namespace/slug #{package.identifier.inspect}")
      end

      errors = Validator.new(package).errors
      return skip(skipped, identifier, errors.join("; ")) if errors.any?

      package
    rescue Psych::Exception => e
      skip(skipped, identifier, "#{Package::DEFINITION_FILE}: #{e.message}")
    end

    def source_owned?(namespace) = @source_namespaces.include?(namespace)

    def source_reason(namespace) = "namespace #{namespace} belongs to a catalog source"

    def skip(skipped, identifier, reason)
      Rails.logger.warn("[Templates::CatalogSync] skipped #{identifier}: #{reason}")
      skipped << { identifier: identifier, reason: reason }
      nil
    end

    # A version number already mirrored with other bytes is refused whole: the head listing keeps what it had.
    def record_version(package, sha, entries, skipped)
      case PackageVersion.record_public!(package, sha)
      when :changed
        skip(skipped, package.identifier, "version #{package.version} changed without a version bump")
        false
      when :unchanged
        row = PackageVersion.public_catalog.find_by!(namespace: package.namespace, slug: package.slug, version: package.version)
        row.restore! unless applicable(entries, package.version)
        true
      else
        true
      end
    end

    def applicable(entries, version)
      matching = Array(entries).select { |entry| entry.applies_to?(version) }
      matching.find { |entry| entry.kind == "revoked" } || matching.first
    end

    # A head whose version is revoked stays revoked whatever revoked.yaml says now: a revocation is never lifted.
    def upsert(package, sha, entries)
      entry = applicable(entries, package.version)
      row = CatalogTemplate.find_or_initialize_by(namespace: package.namespace, slug: package.slug)
      row.assign_package(package, commit_sha: sha, synced_at: @now)
      version = PackageVersion.public_catalog.find_by(namespace: package.namespace, slug: package.slug, version: package.version)
      if entry
        row.assign_attributes(revoked_at: row.revoked_at || @now, revocation_reason: entry.reason)
      elsif version&.revocation_kind == "revoked"
        row.assign_attributes(revoked_at: row.revoked_at || version.revoked_at, revocation_reason: version.revocation_reason)
      else
        row.assign_attributes(revoked_at: nil, revocation_reason: nil)
      end
      row.save!
    end

    def revoke_missing(present:, revocations:)
      scope = CatalogTemplate.listed.where.not(namespace: @source_namespaces).where.not(
        "(namespace || '/' || slug) IN (?)", present.presence || [ "" ]
      )
      count = scope.count
      scope.find_each do |row|
        row.update!(revoked_at: @now, revocation_reason: revocations[row.identifier]&.first&.reason || REMOVED_REASON)
      end
      count
    end

    # Applies each entry to the mirrored versions it names, then withdraws what the repository no longer has.
    def revoke_versions(present:, revocations:)
      revocations.each do |identifier, entries|
        namespace, slug = identifier.split("/", 2)
        next if source_owned?(namespace)

        PackageVersion.public_catalog.where(namespace: namespace, slug: slug).find_each do |version|
          entry = applicable(entries, version.version) or next
          version.revoke!(kind: entry.kind, reason: entry.reason, by: nil)
        end
      end
      PackageVersion.public_catalog.installable.where.not(namespace: @source_namespaces).find_each do |version|
        version.revoke!(kind: "withdrawn", reason: REMOVED_REASON, by: nil) unless present.include?(version.identifier)
      end
    end

    # revoked.yaml: a list of { template: namespace/slug, reason: }. Anything else stops the sync before it writes.
    def parse_revocations(yaml)
      return {} if yaml.blank?

      entries = YAML.safe_load(yaml.force_encoding(Encoding::UTF_8), permitted_classes: [], aliases: false)
      return {} if entries.nil?
      unless entries.is_a?(Array) && entries.all?(Hash)
        raise UnreadableRevocations, "#{REVOKED_FILE} is not a list of { template:, reason: } entries; nothing was synced"
      end

      entries.each_with_object({}) do |entry, acc|
        next unless entry["template"].to_s.include?("/")

        (acc[entry["template"].to_s] ||= []) << Revocation.new(parse_version(entry), parse_kind(entry), parse_reason(entry))
      end
    rescue Psych::Exception => e
      raise UnreadableRevocations, "#{REVOKED_FILE} is unreadable (#{e.message}); nothing was synced"
    end

    def parse_version(entry)
      return nil unless entry.key?("version") && !entry["version"].nil?

      number = Integer(entry["version"].to_s, exception: false)
      number if number&.positive?
    end

    def parse_kind(entry)
      PackageVersion::REVOCATION_KINDS.include?(entry["kind"]) ? entry["kind"] : "revoked"
    end

    def parse_reason(entry)
      entry["reason"].to_s.strip.first(MAX_REASON_LENGTH).presence || DEFAULT_REVOCATION_REASON
    end
  end
end
