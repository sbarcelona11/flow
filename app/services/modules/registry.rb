# frozen_string_literal: true

module Modules
  # What a project can use: the built-in aixle types plus its own enabled module definitions. Resolution never raises
  # while listing; a module that cannot be used is reported with status "invalid" and the reason.
  class Registry
    class Unknown < StandardError; end

    BUILTIN_DIR = Rails.root.join("config/modules/aixle")
    BUILTIN_NAMESPACE = "aixle"
    MAX_TYPE_DEPTH = 8
    X_TYPE = "x-type"
    REPLACED = "its connector was replaced; review the block again."

    Entry = Data.define(:kind, :key, :manifest, :builtin, :status, :reason, :operation, :target, :awaiting_review) do
      def initialize(operation: nil, target: nil, awaiting_review: false, **attributes) = super

      def label = manifest&.label || key
      def executor = manifest&.executor
      def ports = manifest&.ports
      def config = manifest&.config || {}
      def unresolved = status == "unresolved"

      def cost_cents = manifest&.cost_cents

      def effect
        return unless operation

        declared = manifest.effect
        declared && Actions::Effect.at_least?(declared, operation.base_effect) ? declared : operation.base_effect
      end
    end

    def self.builtin_types
      @builtin_types ||= Dir[BUILTIN_DIR.join("*.json")].map { |path| Manifest.parse(File.read(path)) }.freeze
    end

    # @param include_awaiting_review [Boolean] also hold the definitions and operations that wait for their first review,
    #   flagged `awaiting_review` (C12). Save-time checks pass it; whatever runs or offers blocks does not.
    def initialize(project, overlay: nil, binding: nil, include_awaiting_review: false)
      @project = project
      @overlay = overlay
      @overlay_binding = binding
      @include_awaiting_review = include_awaiting_review
      @awaiting = Set.new
      @type_problems = {}
      @heights = {}
      @operation_index = {}
      @broken = []
      @bindings = {}
    end

    # A registry that also holds one candidate manifest, sharing this one's already validated manifests and operation index.
    # `binding` is the candidate's own connection binding, when it is a saved definition that has one.
    def with_overlay(overlay, binding: nil)
      base_manifests
      self.class.new(@project, overlay: overlay, binding: binding, include_awaiting_review: @include_awaiting_review)
                .tap { |other| other.share_base(@base_manifests, @operation_index, @broken, @bindings, @awaiting) }
    end

    def type(ref) = entry(:type, ref)
    def capability(ref) = entry(:capability, ref)
    def block(ref) = entry(:block, ref)

    # The cost a block declares, read from its one definition without parsing the project's other modules.
    # Nil when the reference is unreadable or the block is not enabled.
    def block_cost_cents(ref)
      namespace, slug, version = Manifest.split_ref(ref)
      return unless namespace

      cost = ModuleDefinition.for_project(@project).enabled
                             .where(kind: "block", namespace: namespace, slug: slug, version: version)
                             .pick(Arel.sql("manifest -> 'cost_cents'"))
      cost.is_a?(Integer) ? cost : nil
    end

    def types = listing("type")

    def capabilities = listing("capability")

    def blocks = listing("block")

    def type_problem(key)
      return @type_problems[key] if @type_problems.key?(key)

      @type_problems[key] = compute_type_problem(key, [])
    end

    private

    def base_manifests
      @base_manifests ||= begin
        found = project_manifests.index_by { |manifest| [ manifest.kind, manifest.key ] }
        found.merge!(self.class.builtin_types.index_by { |manifest| [ manifest.kind, manifest.key ] })
        found
      end
    end

    def manifests
      @manifests ||= begin
        found = base_manifests
        found = found.merge([ @overlay.kind, @overlay.key ] => @overlay) if @overlay
        found
      end
    end

    def project_manifests
      @broken = []
      @bindings = {}
      definitions.filter_map do |definition|
        next if definition.namespace == BUILTIN_NAMESPACE

        if definition.package_revoked?
          @broken << broken_entry(definition, "was revoked by its publisher: #{Packages::RevocationCheck.reason_of(definition)}")
          next
        end

        begin
          Manifest.from_hash(definition.manifest).tap do |manifest|
            @bindings[[ manifest.kind, manifest.key ]] = definition.connection_binding if definition.connection_binding
            @awaiting << [ manifest.kind, manifest.key ] unless definition.enabled?
          end
        rescue Manifest::Invalid => e
          @broken << broken_entry(definition, e.message)
          nil
        end
      end
    end

    # Revoked definitions are read too, so that their refs are reported invalid with the publisher's reason rather than
    # unknown.
    def definitions
      scope = ModuleDefinition.for_project(@project)
      usable = @include_awaiting_review ? scope.where(enabled: true).or(scope.where(reviewed_at: nil, rejected_at: nil)) : scope.enabled
      found = usable.or(scope.where.not(package_revoked_at: nil)).to_a
      revoked = found.select(&:package_revoked?)
      ActiveRecord::Associations::Preloader.new(records: revoked, associations: { template_install: :package_version }).call if revoked.any?
      found
    end

    def broken_entry(definition, reason)
      key = "#{definition.namespace}/#{definition.slug}@#{definition.version}"
      Entry.new(kind: definition.kind, key: key, manifest: nil, builtin: false, status: "invalid", reason: reason)
    end

    def broken_of(kind)
      manifests
      @broken.select { |entry| entry.kind == kind }
    end

    def listing(kind)
      (manifests_of(kind).map { |manifest| entry_for(manifest) } + broken_of(kind)).sort_by(&:key)
    end

    def manifests_of(kind)
      manifests.each_value.select { |manifest| manifest.kind == kind }.sort_by(&:key)
    end

    def entry(kind, ref)
      ref = ref.to_s
      manifest = manifests[[ kind.to_s, ref ]]
      unless manifest
        broken = broken_of(kind.to_s).find { |candidate| candidate.key == ref }
        return broken if broken

        raise Unknown, unknown_message(kind, ref)
      end

      entry_for(manifest)
    end

    def unknown_message(kind, ref)
      return "Unknown #{kind} #{ref.inspect}: write it as namespace/slug@version." unless ref.match?(%r{\A[^@]+/[^@]+(@.*)?\z})
      return "Unknown #{kind} #{ref}: a version is required (for example #{ref}@1)." unless ref.include?("@")

      namespace, slug, = Manifest.split_ref(ref)
      base = "#{namespace}/#{slug}@"
      versions = manifests_of(kind.to_s).select { |manifest| "#{manifest.namespace}/#{manifest.slug}@" == base }.map(&:version)
      return "Unknown #{kind} #{ref}." if versions.empty?

      "Unknown #{kind} #{ref}: available versions are #{versions.sort.join(', ')}."
    end

    def entry_for(manifest)
      status, reason, resolved = assess(manifest)
      resolved = resolved.to_h
      awaiting = resolved.delete(:awaiting_review) == true || @awaiting.include?([ manifest.kind, manifest.key ])
      Entry.new(kind: manifest.kind, key: manifest.key, manifest: manifest, builtin: manifest.namespace == BUILTIN_NAMESPACE,
                status: status, reason: reason, awaiting_review: awaiting, **resolved)
    end

    def assess(manifest)
      case manifest.kind
      when "type" then (problem = type_problem(manifest.key)) ? [ "invalid", problem ] : [ "valid", nil ]
      when "capability" then assess_capability(manifest)
      else assess_block(manifest)
      end
    end

    def assess_capability(manifest)
      problem = %w[input output].lazy.filter_map { |side| ref_problem(manifest.public_send(side), "#{side} type") }.first
      problem ? [ "invalid", problem ] : [ "valid", nil ]
    end

    def assess_block(manifest)
      return assess_composite(manifest) if manifest.executor == "composite"

      problem = port_problem(manifest) || config_problem(manifest)
      return [ "invalid", problem ] if problem

      uses = manifest.uses
      return [ "valid", nil ] if uses.nil?

      if uses["capability"]
        missing = manifests.key?([ "capability", uses["capability"] ]) ? nil : unknown_message(:capability, uses["capability"])
        return missing ? [ "invalid", missing ] : [ "unresolved", "No connector provides capability #{uses['capability']} yet." ]
      end

      action_assessment(manifest)
    end

    # A composite is valid when its port types resolve, every id its steps name belongs to this project, and the blocks
    # its action steps name are action blocks (no nesting).
    def assess_composite(manifest)
      problem = composite_port_problem(manifest) || composite_references_problem(manifest) || composite_block_problem(manifest)
      problem ? [ "invalid", problem ] : [ "valid", nil ]
    end

    def composite_port_problem(manifest)
      manifest.ports.each do |side, ports|
        ports.each do |name, port|
          problem = port["type"] && ref_problem(port["type"], "port #{side}.#{name} type")
          return problem if problem
        end
      end
      nil
    end

    def composite_references_problem(manifest)
      Composite::References.new(@project, manifest.graph["steps"]).problem
    end

    def composite_block_problem(manifest)
      manifest.graph["steps"].each do |step|
        ref = step.dig("kind_config", "block")
        next unless ref

        found = manifests[[ "block", ref ]]
        return "step #{step['key']} uses block #{ref}, which this project does not have." unless found
        return "step #{step['key']} uses block #{ref}, which is not an action block (a composite cannot hold another composite)." unless found.executor == "action"
      end
      nil
    end

    def config_problem(manifest)
      type_references(manifest.config).each do |ref|
        problem = ref_problem(ref, X_TYPE)
        return problem if problem
      end
      nil
    end

    def port_problem(manifest)
      ports = manifest.ports || {}
      %w[in out].each do |side|
        ports.fetch(side, {}).each do |name, ref|
          problem = ref_problem(ref, "port #{side}.#{name} type")
          return problem if problem
        end
      end
      nil
    end

    def ref_problem(ref, what)
      base = Manifest.unwrap_list(ref)
      return "#{what} #{ref.inspect} is not a valid reference." unless Manifest.split_ref(base)
      return "#{what} #{base} is unknown to this project: #{unknown_message(:type, base)}" unless manifests.key?([ "type", base ])

      problem = type_problem(base)
      problem && "#{what} #{base} is invalid: #{problem}"
    end

    def compute_type_problem(key, trail)
      return "reference cycle #{(trail + [ key ]).join(' -> ')}" if trail.include?(key)

      @type_problems[key] = resolve_type_problem(key, trail)
    end

    def resolve_type_problem(key, trail)
      manifest = manifests[[ "type", key ]]
      return unknown_message(:type, key) unless manifest

      height = 1
      type_references(manifest.schema).each do |ref|
        base = Manifest.unwrap_list(ref)
        return "#{X_TYPE} #{ref.inspect} is not a valid reference" unless Manifest.split_ref(base)
        return "#{X_TYPE} #{base} is unknown to this project: #{unknown_message(:type, base)}" unless manifests.key?([ "type", base ])

        child = @type_problems.fetch(base) { compute_type_problem(base, trail + [ key ]) }
        return child if child

        height = [ height, @heights.fetch(base, 1) + 1 ].max
      end
      return "nests type references deeper than #{MAX_TYPE_DEPTH} levels" if height > MAX_TYPE_DEPTH

      @heights[key] = height
      nil
    end

    def type_references(schema, found = [])
      case schema
      when Hash
        schema.each do |key, value|
          if key == X_TYPE && value.is_a?(String) then found << value
          else type_references(value, found)
          end
        end
      when Array then schema.each { |item| type_references(item, found) }
      end
      found.uniq
    end

    def action_assessment(manifest)
      uses = manifest.uses
      transport_key = uses["transport"]
      begin
        transport = Connectors::Registry.fetch(transport_key).new
      rescue Connectors::Registry::Unknown
        return [ "invalid", "uses transport #{transport_key.inspect}, which is not registered." ]
      end

      connection, operation = find_operation(transport, uses["connection"], uses["operation"])
      unless operation
        return [ "invalid", "uses #{transport_key} operation #{uses['operation'].inspect} on connection #{uses['connection'].inspect}, which this project does not have." ]
      end

      return [ "invalid", REPLACED ] if replaced?(manifest, transport, connection)

      problem = operation_problem(manifest, operation)
      return [ "invalid", problem ] if problem

      target = Actions::Catalog.new(@project).target_for(transport, connection, operation)
      [ "valid", nil, { operation: operation, target: target, awaiting_review: @awaiting.include?([ transport.class, connection.id ]) } ]
    end

    def operation_problem(manifest, operation)
      effect = manifest.effect
      if effect && !Actions::Effect.at_least?(effect, operation.base_effect)
        return "effect #{effect} is below the operation's own effect #{operation.base_effect}; a block can only raise it."
      end

      arguments = operation.input_schema.is_a?(Hash) ? operation.input_schema["properties"] : nil
      names = arguments.is_a?(Hash) ? arguments.keys.map(&:to_s) : []
      properties = manifest.config.to_h["properties"]
      stray = properties.is_a?(Hash) ? properties.keys.map(&:to_s) - names : []
      "config property #{stray.first} is not an argument of #{manifest.uses['operation']}" if stray.any?
    end

    # A block with no binding (made before bindings existed) still follows its connection's name.
    def replaced?(manifest, transport, connection)
      bound = binding_for(manifest)
      !bound.nil? && bound != ConnectionBinding.key_of(transport, connection)
    end

    def binding_for(manifest)
      return @overlay_binding if @overlay && [ @overlay.kind, @overlay.key ] == [ manifest.kind, manifest.key ]

      base_manifests
      @bindings[[ manifest.kind, manifest.key ]]
    end

    def find_operation(transport, connection_name, operation_name)
      operation_index(transport).fetch(connection_name, []).find { |_, op| op.key == operation_name || op.name == operation_name }
    end

    def operation_index(transport)
      @operation_index[transport.class] ||= begin
        waiting = @include_awaiting_review ? transport.awaiting_connections(@project).to_a : []
        waiting.each { |connection| @awaiting << [ transport.class, connection.id ] }
        (transport.connections(@project).to_a + waiting).each_with_object({}) do |connection, index|
          (index[transport.owner(connection)] ||= []).concat(transport.operations(connection).map { |operation| [ connection, operation ] })
        end
      end
    end

    protected

    def share_base(base_manifests, operation_index, broken, bindings, awaiting)
      @base_manifests = base_manifests
      @operation_index = operation_index
      @broken = broken
      @bindings = bindings
      @awaiting = awaiting
    end
  end
end
