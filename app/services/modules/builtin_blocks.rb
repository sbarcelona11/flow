# frozen_string_literal: true

module Modules
  module BuiltinBlocks
    DIR = Rails.root.join("config/modules/aixle/blocks")
    FORBIDDEN_STEP_FIELDS = (Composite::ID_LISTS.keys + %w[agent_id agent tools skills mcp_servers assets config_items]).freeze
    KIND_CONFIG_KEYS = {
      "wait" => %w[delay_seconds until_context_key],
      "approval" => %w[timeout_seconds on_timeout allow_edit max_revisions]
    }.freeze

    Broken = Data.define(:file, :message)
    Loaded = Data.define(:blocks, :broken)

    module_function

    def all
      loaded = loadable
      if loaded.broken.any?
        raise Manifest::Invalid, loaded.broken.map { |entry| "#{entry.file}: #{entry.message}" }.join("; ")
      end

      loaded.blocks
    end

    def loadable(dir = DIR)
      return read_all(dir) unless dir == DIR

      @loadable ||= read_all(dir)
    end

    def find(ref) = loadable.blocks.find { |manifest| manifest.key == ref.to_s }

    def check!(manifest)
      key = manifest.key
      unless [ manifest.namespace, manifest.kind, manifest.executor ] == [ Registry::BUILTIN_NAMESPACE, "block", "composite" ]
        raise Manifest::Invalid, "Built-in block #{key} must be an aixle composite block."
      end

      manifest.graph["steps"].each { |step| check_step!(key, step) }
      check_ports!(key, manifest)
      manifest
    end

    def read_all(dir)
      blocks = []
      broken = []
      dir.glob("*.json").sort.each do |path|
        file = path.basename.to_s
        manifest = check!(Manifest.parse(File.read(path)))
        raise Manifest::Invalid, "file name must be #{manifest.slug}.json." unless file == "#{manifest.slug}.json"
        raise Manifest::Invalid, "#{manifest.key} is defined more than once." if blocks.any? { |other| other.key == manifest.key }

        blocks << manifest
      rescue Manifest::Invalid => e
        broken << Broken.new(file: file, message: e.message)
      end
      Loaded.new(blocks: blocks.sort_by(&:key).freeze, broken: broken.freeze)
    end

    def check_step!(key, step)
      raise Manifest::Invalid, "Built-in block #{key} step #{step['key']} is an action step." if step["kind"] == "action"

      forbidden = (step.keys & FORBIDDEN_STEP_FIELDS).first
      raise Manifest::Invalid, "Built-in block #{key} step #{step['key']} names #{forbidden}." if forbidden

      extra = step["kind_config"].to_h.keys - KIND_CONFIG_KEYS.fetch(step["kind"], [])
      raise Manifest::Invalid, "Built-in block #{key} step #{step['key']} kind_config names #{extra.first}." if extra.any?
    end

    def check_ports!(key, manifest)
      known = Registry.builtin_types.to_set(&:key)
      manifest.ports.each do |side, ports|
        ports.each do |name, port|
          type = port["type"]
          next if type.nil? || known.include?(Manifest.unwrap_list(type))

          raise Manifest::Invalid, "Built-in block #{key} port #{side}.#{name} uses #{type}, which is not a built-in type."
        end
      end
    end
  end
end
