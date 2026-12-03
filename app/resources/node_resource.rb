# frozen_string_literal: true

class NodeResource < ApplicationResource
  preserve_keys :in_ports, :out_ports, :settings

  typelize id: :string, name: :string, category: "'Start' | 'AI' | 'Apps' | 'Data' | 'Logic' | 'Review' | 'Delivery' | 'Media'",
           origin: "'core' | 'builtin' | 'project' | 'company'", in_ports: "Record<string, string>", out_ports: "Record<string, string>",
           settings: "Record<string, unknown>", effect: "'read' | 'write' | 'send' | 'irreversible' | null",
           connection: "{ connectorId: number; connectorName: string; state: 'connected' | 'needs_connection' | 'needs_secret' | 'waiting_review'; connectPath: string | null } | null"
  attributes :id, :name, :category, :origin, :in_ports, :out_ports, :settings, :effect, :connection
end
