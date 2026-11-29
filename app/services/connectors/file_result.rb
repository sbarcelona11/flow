# frozen_string_literal: true

module Connectors
  FileResult = Data.define(:io, :content_type, :bytes, :provenance) do
    def initialize(io:, content_type:, bytes:, provenance: nil) = super
  end
end
