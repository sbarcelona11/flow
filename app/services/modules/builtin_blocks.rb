# frozen_string_literal: true

module Modules
  module BuiltinBlocks
    DIR = Rails.root.join("config/modules/aixle/blocks")
    FORBIDDEN_STEP_FIELDS = (Composite::ID_LISTS.keys + %w[agent_id agent tools skills mcp_servers assets config_items]).freeze

    module_function

    def all
      @all ||= DIR.glob("*.json").map { |path| check!(Manifest.parse(File.read(path))) }.sort_by(&:key).freeze
    end

    def find(ref) = all.find { |manifest| manifest.key == ref.to_s }

    def check!(manifest)
      key = manifest.key
      unless [ manifest.namespace, manifest.kind, manifest.executor ] == [ Registry::BUILTIN_NAMESPACE, "block", "composite" ]
        raise Manifest::Invalid, "Built-in block #{key} must be an aixle composite block."
      end

      manifest.graph["steps"].each do |step|
        raise Manifest::Invalid, "Built-in block #{key} step #{step['key']} is an action step." if step["kind"] == "action"

        forbidden = (step.keys & FORBIDDEN_STEP_FIELDS).first
        raise Manifest::Invalid, "Built-in block #{key} step #{step['key']} names #{forbidden}." if forbidden
      end

      manifest.ports.each do |side, ports|
        ports.each do |name, port|
          type = port["type"]
          next if type.nil? || Manifest.unwrap_list(type).start_with?("#{Registry::BUILTIN_NAMESPACE}/")

          raise Manifest::Invalid, "Built-in block #{key} port #{side}.#{name} uses #{type}, which is not a built-in type."
        end
      end
      manifest
    end
  end
end
