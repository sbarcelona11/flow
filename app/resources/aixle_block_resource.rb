# frozen_string_literal: true

# A built-in composite block, straight from its shipped manifest.
class AixleBlockResource < ApplicationResource
  preserve_keys :ports, :composite

  typelize key: :string, label: :string, description: "string | null", executor: "'composite'",
           ports: "{ in?: Record<string, string>; out?: Record<string, string> }", effect: "null", version: :number,
           source: "'aixle'", available: :boolean, unavailable_reason: "string | null",
           composite: Modules::Composite::SUMMARY_TYPE

  attribute(:key) { |manifest| manifest.key }
  attribute(:label) { |manifest| manifest.label }
  attribute(:description) { |manifest| manifest.description }
  attribute(:executor) { |manifest| manifest.executor }
  attribute(:effect) { nil }
  attribute(:version) { |manifest| manifest.version }
  attribute(:source) { "aixle" }
  attribute(:ports) do |manifest|
    manifest.ports.transform_values { |side| side.filter_map { |name, port| [ name, port["type"] ] if port["type"] }.to_h }
  end
  attribute(:composite) { |manifest| Modules::Composite.port_summary(manifest) }
  attribute(:available) { true }
  attribute(:unavailable_reason) { nil }
end
