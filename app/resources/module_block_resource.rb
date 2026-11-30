# frozen_string_literal: true

class ModuleBlockResource < ApplicationResource
  NOT_ADDABLE = "Only action and composite blocks can be added as steps."

  preserve_keys :ports, :config, :composite

  typelize key: :string, label: :string, description: "string | null", executor: "'action' | 'agent' | 'control' | 'composite' | null",
           ports: "{ in?: Record<string, string>; out?: Record<string, string> }", config: "Record<string, unknown>",
           status: "'valid' | 'invalid' | 'unresolved'", reason: "string | null", unresolved: :boolean,
           effect: "'read' | 'write' | 'send' | 'irreversible' | null",
           target: "{ type: 'mcp_tool' | 'wrapper' | 'rest_operation'; connection: string | null; operation: string; " \
                   "name: string; mcpServerId: number | null; tool: string | null; toolId: number | null; " \
                   "apiOperationId: number | null } | null"
  attributes :key, :label, :executor, :config, :status, :reason, :unresolved, :effect

  typelize origin: "'web' | 'builder' | 'mcp' | 'package' | 'builtin' | null", review_state: "'reviewed' | 'waiting' | 'rejected' | null"
  attribute(:origin) { |entry| entry.builtin ? "builtin" : definition_for(entry)&.origin }
  attribute(:review_state) { |entry| entry.builtin ? "reviewed" : definition_for(entry)&.review_state }

  typelize source: "'project'", version: :number,
           from_package: "{ ref: string; trust: 'company' | 'verified' | 'community' } | null",
           available: :boolean, unavailable_reason: "string | null"
  attribute(:source) { "project" }
  attribute(:version) { |entry| entry.manifest&.version || Modules::Manifest.split_ref(entry.key)&.last }
  attribute(:from_package) { |entry| Packages::Permissions.source_of(definition_for(entry)) }
  attribute(:available) { |entry| addable?(entry) }
  attribute(:unavailable_reason) { |entry| addable?(entry) ? nil : (entry.reason || NOT_ADDABLE) }

  typelize output_file: "string | null"
  attribute(:output_file) { |entry| Modules::BlockOutput.file_name(entry) if entry.executor == "action" && entry.target }

  attribute(:description) { |entry| entry.manifest&.description }
  # A composite's ports carry more than a type; `composite` holds them in full, `ports` keeps the typed ones.
  attribute(:ports) do |entry|
    ports = entry.ports || {}
    out = ports["out"].to_h
    ports = ports.merge("out" => out.merge(out.keys.first => Modules::PortTypes::FILE)) if Modules::BlockOutput.image?(entry) && out.any?
    entry.executor == "composite" ? ports.transform_values { |side| side.filter_map { |name, port| [ name, port["type"] ] if port["type"] }.to_h } : ports
  end

  typelize composite: "#{Modules::Composite::SUMMARY_TYPE} | null"
  attribute :composite do |entry|
    Modules::Composite.port_summary(entry.manifest) if entry.executor == "composite"
  end

  attribute :target do |entry|
    target = entry.target
    next unless target

    { type: target.type, connection: target.server_name, operation: entry.operation.key, name: target.name,
      mcp_server_id: target.mcp_server_id, tool: target.tool, tool_id: target.tool_id,
      api_operation_id: target.api_operation_id }
  end

  private

  def addable?(entry) = entry.status == "valid" && %w[action composite].include?(entry.executor)

  def definition_for(entry)
    (params[:definitions] || {})[entry.key]
  end
end
