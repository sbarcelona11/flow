# frozen_string_literal: true

class CompanyBlockResource < ApplicationResource
  preserve_keys :ports

  typelize key: :string, label: :string, description: "string | null", executor: "'action' | 'agent' | 'control' | 'composite' | null",
           ports: "{ in?: Record<string, string>; out?: Record<string, string> }",
           effect: "'read' | 'write' | 'send' | 'irreversible' | null", version: :number, source: "'company'",
           package: "{ ref: string; namespace: string; slug: string; version: number; name: string }",
           state: "'available' | 'installed' | 'update_available' | 'revoked'", installed_version: "number | null", install_id: "number | null",
           used_by: :number, available: :boolean, unavailable_reason: "string | null"

  attribute(:key) { |entry| entry.key }
  attribute(:label) { |entry| entry.manifest.label }
  attribute(:description) { |entry| entry.manifest.description }
  attribute(:executor) { |entry| entry.manifest.executor }
  attribute(:effect) { |entry| entry.manifest.effect }
  attribute(:version) { |entry| entry.manifest.version }
  attribute(:source) { "company" }
  attribute(:ports) do |entry|
    ports = entry.manifest.ports || {}
    entry.manifest.executor == "composite" ? ports.transform_values { |side| side.filter_map { |name, port| [ name, port["type"] ] if port["type"] }.to_h } : ports
  end
  attribute(:package) do |entry|
    version = entry.package_version
    { ref: version.ref, namespace: version.namespace, slug: version.slug, version: version.version, name: version.name }
  end

  attributes :state, :installed_version, :install_id, :used_by, :available, :unavailable_reason
end
