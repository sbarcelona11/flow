# frozen_string_literal: true

module Modules
  module Composite
    # A composite names project rows by id. A composite in a package names them by package key instead, because an id means
    # nothing in another project: `to_keys` is the export direction and `to_ids` the install direction. Both return copies of
    # the graph steps and never touch the originals.
    #
    # A manifest that still carries keys is not usable in a project (References#problem says so); it becomes usable only
    # through `to_ids`, with the rows the installer created.
    module PackageKeys
      LISTS = { "tool_ids" => [ "tools", :tools ], "skill_ids" => [ "skills", :skills ], "mcp_server_ids" => [ "mcp_servers", :mcp_servers ],
                "asset_ids" => [ "assets", :assets ], "config_item_ids" => [ "config_items", :config_items ] }.freeze
      TOKENS = { "asset" => :assets, "mcp" => :mcp_servers, "tool" => :tools, "skill" => :skills, "config_item" => :config_items }.freeze
      STEP_FIELDS = (%w[agent] + LISTS.values.map(&:first)).freeze
      CONFIG_FIELDS = %w[mcp_server api_connector api_operation package].freeze

      Unmapped = Class.new(StandardError)

      module_function

      def keyed?(step)
        STEP_FIELDS.any? { |field| step.key?(field) } || CONFIG_FIELDS.any? { |field| step["kind_config"].to_h.key?(field) }
      end

      # @param namer [#agent, #row, #rest_operation] answers with a package key (a Config Item's name) for a row id, or nil
      #   when the row cannot be carried (the caller has recorded why)
      def to_keys(steps, namer)
        steps.map do |step|
          copy = step.deep_dup
          copy["agent"] = namer.agent(copy.delete("agent_id")) if copy["agent_id"]
          LISTS.each do |field, (list, kind)|
            ids = copy.delete(field)
            copy[list] = ids.filter_map { |id| namer.row(kind, id) } if ids.present?
          end
          config_to_keys(copy, namer)
          map_texts(copy) { |text| text_to_keys(text, namer) }
          copy.compact
        end
      end

      # @param rows [Hash] `{agents: {key => id}, tools: {...}, skills:, mcp_servers:, assets:, config_items: {name => id},
      #   api_operations: {[connector key, operation name, package] => id}}`
      # @raise [Unmapped] when a key names no row
      def to_ids(steps, rows)
        steps.map do |step|
          copy = step.deep_dup
          copy["agent_id"] = look(rows, :agents, copy.delete("agent")) if copy.key?("agent")
          LISTS.each do |field, (list, kind)|
            keys = copy.delete(list)
            copy[field] = keys.map { |key| look(rows, kind, key) } if keys
          end
          config_to_ids(copy, rows)
          map_texts(copy) { |text| text_to_ids(text, rows) }
          copy
        end
      end

      def config_to_keys(step, namer)
        config = step["kind_config"]
        return unless config

        config["mcp_server"] = namer.row(:mcp_servers, config.delete("mcp_server_id")) if config["mcp_server_id"]
        return unless config["api_operation_id"]

        target = namer.rest_operation(config.delete("api_operation_id"))
        config.merge!(target) if target
      end

      def config_to_ids(step, rows)
        config = step["kind_config"]
        return unless config

        config["mcp_server_id"] = look(rows, :mcp_servers, config.delete("mcp_server")) if config.key?("mcp_server")
        return unless config.key?("api_operation")

        address = [ config.delete("api_connector"), config.delete("api_operation"), config.delete("package") ]
        config["api_operation_id"] = rows.fetch(:api_operations, {}).fetch(address) do
          raise Unmapped, "no installed REST operation for #{address.compact.join(' / ')}"
        end
      end

      def look(rows, kind, key)
        rows.fetch(kind, {}).fetch(key) { raise Unmapped, "no installed #{kind.to_s.tr('_', ' ')} for #{key.inspect}" }
      end

      def text_to_keys(text, namer)
        InstructionReferences.rewrite_tokens(text) do |type, body, token|
          kind = TOKENS[type]
          next unless kind && body.match?(InstructionReferences::ID)

          key = namer.row(kind, body.to_i)
          key ? "{{#{type}:#{key}}}" : token
        end
      end

      def text_to_ids(text, rows)
        InstructionReferences.rewrite_tokens(text) do |type, body, _token|
          kind = TOKENS[type]
          next unless kind && !body.match?(InstructionReferences::ID)

          "{{#{type}:#{look(rows, kind, body)}}}"
        end
      end

      def map_texts(step, &block)
        step["instructions"] = yield(step["instructions"]) if step["instructions"]
        step["sub_steps"]&.each { |sub| sub["instructions"] = yield(sub["instructions"]) if sub["instructions"] }
        arguments = step.dig("kind_config", "arguments")
        step["kind_config"]["arguments"] = map_arguments(arguments, &block) if arguments
      end

      # A file link's reference is never a row of the package: a key must not turn into the id of a file of whoever installs it.
      def map_arguments(value, &block)
        case value
        when String then yield value
        when Hash then Actions::FileLinks.link?(value) ? value : value.transform_values { |item| map_arguments(item, &block) }
        when Array then value.map { |item| map_arguments(item, &block) }
        else value
        end
      end
    end
  end
end
