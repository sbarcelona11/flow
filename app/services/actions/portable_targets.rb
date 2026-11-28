# frozen_string_literal: true

module Actions
  module PortableTargets
    NAMES = { "transform" => "Transform data", "http_request" => "Read a URL" }.freeze

    module_function

    def refusal(kind_config)
      name = NAMES[kind_config.to_h["target"]]
      "#{name} steps can't be put in a package or a block yet." if name
    end
  end
end
