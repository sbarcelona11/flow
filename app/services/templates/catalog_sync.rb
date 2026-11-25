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

    # A source's own limit, hit before anything is written.
    SourceRefused = Class.new(StandardError)

    MAX_SOURCE_PACKAGES = 200
    MAX_RECORDED_SKIPS = 50
    SOURCE_FAILURES = [
      RepositoryClient::Error, Tarball::TooLarge, UnreadableRevocations, SourceRefused, ActiveRecord::RecordInvalid,
      Zlib::Error, Gem::Package::Error, EOFError
    ].freeze

    Result = Struct.new(:commit_sha, :upserted, :skipped, :revoked, :unchanged, :error, keyword_init: true) do
      def to_s
        base = "commit=#{commit_sha} upserted=#{upserted} skipped=#{skipped.size} revoked=#{revoked} unchanged=#{unchanged}"
        error ? "#{base} error=#{error}" : base
      end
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

    def initialize(client: nil, now: Time.current, source: nil)
      @source = source
      raise ArgumentError, "source #{source.namespace} is suspended" if source&.suspended?

      @client = client || (source ? RepositoryClient.new(repository: source.repository, branch: source.branch) : RepositoryClient.new)
      @now = now
    end

    def call
      return call_source if @source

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

    # A source is untrusted input: its registry is the source row, its namespace is the only one it may write, and a
    # failure that stops the run is recorded on the source with nothing else written, so a 404 never withdraws a version.
    def call_source
      @source_namespaces = []
      sha = @client.head_sha
      if sha == @source.last_commit_sha
        @source.update!(last_synced_at: @now, last_error: nil)
        @source.refresh_namespace!(now: @now)
        sweep_revoked
        return Result.new(commit_sha: sha, upserted: 0, skipped: [], revoked: 0, unchanged: true)
      end

      tree = Tarball.extract(@client.tarball(sha))
      packages = self.class.group_packages(tree)
      if packages.size > MAX_SOURCE_PACKAGES
        raise SourceRefused, "the repository holds #{packages.size} packages; a source may hold at most #{MAX_SOURCE_PACKAGES}"
      end

      revocations = parse_revocations(tree[REVOKED_FILE]).select { |identifier, _| identifier.start_with?("#{@source.namespace}/") }
      skipped = []
      @waiting = []
      upserted = 0
      revoked = 0
      suspended = false
      CatalogTemplate.transaction do
        if @source.lock!.suspended?
          suspended = true
          raise ActiveRecord::Rollback
        end
        lock_source_packages(packages.keys)
        @source.refresh_namespace!(now: @now)
        packages.each do |identifier, files|
          package = build_source_package(identifier, files, skipped) or next
          next unless record_version(package, sha, revocations[identifier], skipped)

          upserted += 1 if upsert_head(package, sha, revocations[identifier])
        end
        revoked = revoke_missing(present: packages.keys, revocations: revocations)
        revoke_versions(present: packages.keys, revocations: revocations)
        record_source_run(sha, skipped)
      end
      return Result.new(commit_sha: nil, upserted: 0, skipped: [], revoked: 0, unchanged: false, error: "source #{@source.namespace} was suspended during the sync") if suspended

      sweep_revoked
      Result.new(commit_sha: sha, upserted: upserted, skipped: skipped, revoked: revoked, unchanged: false)
    rescue *SOURCE_FAILURES => e
      message = "#{e.class.name.demodulize}: #{e.message}".truncate(1000)
      Rails.logger.warn("[Templates::CatalogSync] source #{@source.namespace} failed: #{message}")
      @source.update!(last_synced_at: @now, last_error: message)
      Result.new(commit_sha: nil, upserted: 0, skipped: [], revoked: 0, unchanged: false, error: message)
    end

    def lock_source_packages(present)
      prefix = "#{@source.namespace}/"
      identifiers = present.select { |identifier| identifier.start_with?(prefix) }
      identifiers += CatalogTemplate.where(namespace: @source.namespace).pluck(:slug).map { |slug| "#{prefix}#{slug}" }
      identifiers += PackageVersion.public_catalog.where(namespace: @source.namespace).distinct.pluck(:slug).map { |slug| "#{prefix}#{slug}" }
      identifiers.uniq.sort.each { |identifier| CatalogTemplate.lock_head(*identifier.split("/", 2)) }
    end

    # A package waiting on a dependency depends on catalog state that moves without a new commit, so the commit stays
    # unmirrored (the rerun is idempotent) and the wait is shown on the source.
    def record_source_run(sha, skipped)
      attributes = { last_synced_at: @now, last_skipped: skipped.first(MAX_RECORDED_SKIPS).map { |entry| recorded_skip(entry) } }
      if @waiting.empty?
        attributes.merge!(last_commit_sha: sha, last_error: nil)
      else
        attributes[:last_error] = "#{@waiting.size} package(s) waiting on dependencies: #{@waiting.join(', ')}".truncate(1000)
      end
      @source.update!(**attributes)
    end

    def recorded_skip(entry) = { identifier: entry[:identifier].to_s.truncate(200), reason: entry[:reason].to_s.truncate(500) }

    def build_source_package(identifier, files, skipped)
      namespace, = identifier.split("/", 2)
      return skip(skipped, identifier, "namespace #{namespace} is not this source's namespace #{@source.namespace}") unless namespace == @source.namespace

      package = build_package(identifier, files, nil, skipped) or return
      refused = DeclarativeCheck.errors(package)
      return skip(skipped, identifier, refused.join("; ")) if refused.any?

      unresolved = unresolved_dependency(package)
      if unresolved
        @waiting << identifier
        return skip(skipped, identifier, unresolved)
      end

      package
    rescue ActiveRecord::RecordInvalid => e
      skip(skipped, identifier, "#{e.class.name.demodulize}: #{e.message}".truncate(300))
    rescue ActiveRecord::ActiveRecordError
      raise
    rescue StandardError => e
      skip(skipped, identifier, "#{e.class.name.demodulize}: #{e.message}".truncate(300))
    end

    def unresolved_dependency(package)
      package.dependencies.each do |dependency|
        namespace, slug, number = Modules::Manifest.split_ref(dependency[:ref].to_s)
        return "#{dependency[:ref].inspect} is not a package reference" unless namespace
        next if namespace == @source.namespace || dependency[:source] == "company"

        row = PackageVersion.public_catalog.installable.find_by(namespace: namespace, slug: slug, version: number)
        return "requires #{dependency[:ref]}, which is not an approved public version" unless row
        return "requires #{dependency[:ref]} with a digest that does not match the catalog" unless row.package_digest == dependency[:digest]
      end
      nil
    end

    def upsert_head(package, sha, entries)
      CatalogTemplate.lock_head(package.namespace, package.slug)
      version = PackageVersion.public_catalog.find_by!(namespace: package.namespace, slug: package.slug, version: package.version)
      return false unless version.approved?

      head = CatalogTemplate.lock.find_by(namespace: package.namespace, slug: package.slug)
      return false if head && package.version < head.version

      upsert(package, sha, entries)
      true
    end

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
      return skip(skipped, identifier, "namespace #{namespace} is not registered in #{NamespaceRegistry::FILE}") unless @source || registry[namespace]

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
      case PackageVersion.record_public!(package, sha, review_state: new_version_state)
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

    def new_version_state = @source&.review_required ? "held" : "approved"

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
      scope = (@source ? CatalogTemplate.where(namespace: @source.namespace) : CatalogTemplate.where.not(namespace: @source_namespaces)).listed.where.not(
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
      withdrawable = if @source
        PackageVersion.public_catalog.where(namespace: @source.namespace, revoked_at: nil)
      else
        PackageVersion.public_catalog.installable.where.not(namespace: @source_namespaces)
      end
      withdrawable.find_each do |version|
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
