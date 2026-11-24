# frozen_string_literal: true

module Packages
  # Resolves a package's `requires.packages` to the exact version rows an install would use (C6). Each pin names a
  # version AND a digest, and both must match; a row's own bytes must still hash to the digest it was recorded with,
  # because a version row is immutable in the model only. Resolution is transitive and bounded, a package needed at two
  # versions is refused, and a dependency already installed in the project at the same version and digest is reused.
  #
  # A company pin (`source: company`) resolves in the installing company's catalog only, and a public pin in the public
  # mirror only: a company can't shadow a public package by publishing one with the same name.
  class Resolver
    Result = Data.define(:order, :reused, :errors) do
      def ok? = errors.empty?
    end

    RESERVED_NAMESPACE = SectionCheck::RESERVED_NAMESPACE
    DEPENDENCY_SECTIONS = %w[api_connectors modules].freeze

    # @param lock [Boolean] share-lock every version row read, so a revocation can't land between the check and the install
    def initialize(root:, company:, project:, lock: false)
      @root = root
      @company = company
      @project = project
      @lock = lock
    end

    def call
      @order = []
      @reused = {}
      @errors = []
      @seen = {}
      root = @lock ? PackageVersion.lock("FOR SHARE").find(@root.id) : @root
      if visible?(root)
        @seen[root.identifier] = [ root.version, root.package_digest, root.private? ]
        visit(root, [ root.identifier ], 0)
      else
        @errors << "#{root.ref} was not found"
      end
      Result.new(order: @order, reused: @reused, errors: @errors.uniq)
    end

    private

    def visible?(version) = version.company_id.nil? ? version.approved? : version.company_id == @company&.id

    def visit(version, trail, depth)
      package = verified_package(version) or return

      package.dependencies.each do |dependency|
        break if @errors.any? { |message| message.start_with?("this install needs") }

        follow(dependency, version, trail, depth + 1)
      end
      @order << version
    end

    def follow(dependency, dependent, trail, depth)
      namespace, slug, number = Modules::Manifest.split_ref(dependency[:ref].to_s)
      return @errors << "#{dependent.ref} requires #{dependency[:ref].inspect}, which is not a package reference" unless namespace

      identifier = "#{namespace}/#{slug}"
      company = dependency[:source] == "company"
      return @errors << "dependency cycle: #{(trail + [ identifier ]).join(' -> ')}" if trail.include?(identifier) && @seen[identifier]&.first == number
      return if already_seen?(identifier, number, dependency[:digest], company)
      return @errors << "#{identifier}@#{number} is more than #{LIMITS[:dependency_depth]} dependencies deep" if depth > LIMITS[:dependency_depth]
      return if reuse?(identifier, namespace, slug, number, dependency[:digest])

      if @seen.size >= LIMITS[:packages_per_resolution]
        @errors << "this install needs more than #{LIMITS[:packages_per_resolution]} packages"
        return
      end

      row = lookup(namespace, slug, number, company)
      return @errors << "#{identifier}@#{number} was not found" unless row
      return @errors << "#{row.ref} does not match the digest #{dependent.identifier} pins" unless row.package_digest == dependency[:digest]

      @seen[identifier] = [ number, dependency[:digest], company ]
      visit(row, trail + [ identifier ], depth)
    end

    def already_seen?(identifier, number, digest, company)
      seen = @seen[identifier]
      return false unless seen

      if seen.first != number
        @errors << "#{identifier} is needed at #{seen.first} and #{number}"
      elsif seen[1] != digest
        @errors << "#{identifier}@#{number} is pinned with two different digests"
      elsif seen[2] != company
        @errors << "#{identifier}@#{number} is needed both from the public catalog and from your company's"
      end
      true
    end

    # An install of the same package in the project: the same bytes are reused, anything else waits for an upgrade.
    def reuse?(identifier, namespace, slug, number, digest)
      return false unless @project

      installs = @project.template_installs.where(namespace: namespace, slug: slug, uninstalled_at: nil).includes(:package_version)
      return false if installs.empty?

      same = installs.find { |install| install.version == number && install.package_digest == digest }
      unless same
        @errors << "#{identifier} is installed at version #{installs.map(&:version).max} in this project; upgrade it to version #{number} first"
        return true
      end
      unless same.package_version
        @errors << "#{identifier}@#{number} in this project was installed before package versions were recorded; uninstall it first"
        return true
      end
      if same.package_version.revocation_kind == "revoked"
        @errors << "#{identifier}@#{number} in this project was revoked by its publisher: #{same.package_version.revocation_reason}"
        return true
      end

      @seen[identifier] = [ number, digest, same.package_version.private? ]
      @reused["#{identifier}@#{number}"] = same
      true
    end

    def lookup(namespace, slug, number, company)
      scope = company ? (@company ? PackageVersion.for_company(@company) : PackageVersion.none) : PackageVersion.public_catalog.approved
      scope = scope.lock("FOR SHARE") if @lock
      scope.find_by(namespace: namespace, slug: slug, version: number)
    end

    # The row's package, once it is proven to be the bytes the row was recorded with and to say what the row says.
    def verified_package(version)
      package = nil
      problem = revocation_problem(version) || namespace_problem(version)
      unless problem
        package = version.to_package
        problem = identity_problem(version, package) || content_problem(version, package)
      end
      return package unless problem

      @errors << problem
      nil
    rescue ArgumentError, KeyError => e
      @errors << "#{version.ref} can't be read (#{e.class.name.demodulize})"
      nil
    end

    def identity_problem(version, package)
      return "#{version.ref} does not match its recorded digest" unless package.digest == version.package_digest

      claimed = "#{package.identifier}@#{package.version}"
      "#{version.ref} holds #{claimed}" unless claimed == version.ref
    end

    def revocation_problem(version)
      return unless version.revoked?

      "#{version.ref} was #{version.revocation_kind} by its publisher: #{version.revocation_reason}"
    end

    def namespace_problem(version)
      return "#{version.ref} uses the reserved namespace #{RESERVED_NAMESPACE}" if version.namespace == RESERVED_NAMESPACE
      return unless version.private? && version.namespace != version.company&.slug

      "#{version.ref} is published by #{version.company&.name} under another company's namespace"
    end

    def content_problem(version, package)
      errors = Templates::Validator.new(package, public_catalog: !version.private?).errors
      return "#{version.ref} is not valid: #{errors.first(3).join('; ')}" if errors.any?
      return if version == @root

      extra = Templates::Package::RESOURCE_SECTIONS - DEPENDENCY_SECTIONS
      brought = extra.select { |section| package.definition[section].present? } + (package.section("triggers").any? ? %w[triggers] : [])
      return if brought.empty?

      "#{version.ref} brings #{brought.join(', ').tr('_', ' ')}; a dependency can only bring REST connectors and modules"
    end
  end
end
