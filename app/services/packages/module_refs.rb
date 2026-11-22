# frozen_string_literal: true

module Packages
  # The places a module manifest names another module, so that an export can find the modules a block needs and rename
  # the ones it ships. A reference is a string in a known position, never a substring of free text: a description that
  # happens to read like a reference is left alone.
  module ModuleRefs
    module_function

    # @yield [kind, ref] kind is "type", "capability" or "block"; a `list<ref>` yields its element ref. Return the ref to put
    #   there, or nil to keep it.
    # @return [Hash] a copy of the manifest data
    def rewrite(data, &block)
      copy = data.deep_dup
      port_refs(copy, &block)
      %w[input output].each { |field| copy[field] = swap("type", copy[field], &block) if copy[field].is_a?(String) }
      uses = copy["uses"]
      uses["capability"] = swap("capability", uses["capability"], &block) if uses.is_a?(Hash) && uses["capability"].is_a?(String)
      %w[config schema].each { |field| x_types(copy[field], &block) }
      Array(copy.dig("graph", "steps")).each do |step|
        config = step["kind_config"]
        config["block"] = swap("block", config["block"], &block) if config.is_a?(Hash) && config["block"].is_a?(String)
      end
      copy
    end

    # @return [Array<Array(String, String)>] every `[kind, ref]` the manifest names
    def refs(data)
      found = []
      rewrite(data) do |kind, ref|
        found << [ kind, ref ]
        nil
      end
      found.uniq
    end

    def port_refs(copy, &block)
      ports = copy["ports"]
      return unless ports.is_a?(Hash)

      ports.each_value do |side|
        next unless side.is_a?(Hash)

        side.each do |name, port|
          if port.is_a?(String) then side[name] = swap("type", port, &block)
          elsif port.is_a?(Hash) && port["type"].is_a?(String) then port["type"] = swap("type", port["type"], &block)
          end
        end
      end
    end

    def x_types(node, &block)
      case node
      when Hash
        node.each do |key, value|
          if key == Modules::Registry::X_TYPE && value.is_a?(String) then node[key] = swap("type", value, &block)
          else x_types(value, &block)
          end
        end
      when Array then node.each { |item| x_types(item, &block) }
      end
    end

    def swap(kind, value)
      list = Modules::Manifest::LIST_REF.match(value)
      base = list ? list[:ref] : value
      return value unless Modules::Manifest.split_ref(base)

      replaced = yield(kind, base) || base
      list ? "list<#{replaced}>" : replaced
    end
  end
end
