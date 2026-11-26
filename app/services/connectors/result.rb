# frozen_string_literal: true

module Connectors
  Result = Struct.new(:ok, :structured, :text, :error, :unknown, :status, :config_item_names, :redactor,
                      :file, :notes, keyword_init: true) do
    def initialize(ok: false, unknown: false, config_item_names: [], notes: [], **rest)
      super
    end

    def ok? = ok == true
    def unknown? = unknown == true
  end
end
