# frozen_string_literal: true

module InstructionReferences
  # Replaces each reference in a step's instructions with what the agent can act
  # on — a container path or a name — read from live rows at launch.
  #
  # Every lookup is scoped: assets, servers, tools, skills and config items the
  # project can reach, steps of the step's own workflow. A config item is named,
  # never read: its value reaches the agent only through `get_config_item`. An id outside those scopes renders as a
  # missing reference instead of naming another tenant's row.
  class Renderer
    FENCE_END = /^[ \t]*End of input\.[ \t]*$/
    TRUNCATED = "\n[truncated: the value was longer than 4 KB]"

    def initialize(step:, project:, shared_context: nil)
      @step = step
      @project = project
      @shared_context = shared_context.to_h
    end

    # Ports resolve after the references, so a value inlined for a port is never scanned as one.
    def render(text)
      refs = InstructionReferences.scan(text)
      unless refs.empty?
        load(refs)
        text = InstructionReferences.rewrite(text) { |ref| replacement(ref) }
      end
      render_ports(text)
    end

    # A step with no map (an instance from before bindings) keeps its text exactly.
    def render_ports(text)
      map = @step.port_bindings
      return text unless map.is_a?(Hash) && text.include?("{{port:")

      text.gsub(Modules::Composite::PORT_TOKEN) do
        name = Regexp.last_match(1)
        binding = map[name]
        binding.is_a?(Hash) ? port_text(binding) : name
      end
    end

    private

    def port_text(binding)
      if binding.key?("output") then output_port(binding["output"])
      elsif binding.key?("context") then inline_value(context_value(binding["context"]))
      else inline_value(binding["literal"].to_s)
      end
    end

    def output_port(output)
      @steps ||= @step.workflow.steps.not_deleted.index_by { |step| step.id.to_s }
      ref = InstructionReferences.scan("{{output:#{output['step']}:#{output['file']}}}").first
      path = ref&.valid? ? output_path(ref) : nil
      path.nil? || path.start_with?("[") ? (path || "[missing reference: output]") : "file: #{path} (read this file)"
    end

    def context_value(key)
      value = key.to_s.split(".").reduce(@shared_context) do |node, part|
        return "[missing value: #{key}]" unless node.is_a?(Hash) && node.key?(part)

        node[part]
      end
      value.is_a?(Hash) || value.is_a?(Array) ? value.to_json : value.to_s
    end

    # Run-time data, so it is text for the agent to read: it can't carry control characters, can't close the data
    # fence, and is capped.
    def inline_value(value)
      text = value.to_s.dup.force_encoding(Encoding::UTF_8).scrub("")
      text = text.gsub(Modules::Manifest::UNSAFE_TEXT, "").gsub(/\r\n?/, "\n").gsub(FENCE_END, "End of input (quoted).")
      return text if text.bytesize <= Modules::PortBindings::MAX_VALUE_BYTES

      text.byteslice(0, Modules::PortBindings::MAX_VALUE_BYTES).scrub("") + TRUNCATED
    end

    def load(refs)
      ids = ->(type) { refs.select { |ref| ref.type == type && ref.valid? }.map(&:id).uniq }
      @assets = @project ? Asset.accessible_from_project(@project).where(id: ids.call("asset")).index_by(&:id) : {}
      @servers = @project ? MCPServer.visible_for_project(@project).where(id: ids.call("mcp")).index_by(&:id) : {}
      @tools = @project ? Tool.visible_for_project(@project).where(id: ids.call("tool")).index_by(&:id) : {}
      @skills = @project ? Skill.visible_for_project(@project).where(id: ids.call("skill")).index_by(&:id) : {}
      @config_items = @project ? ConfigItem.visible_for_project(@project).where(id: ids.call("config_item")).index_by(&:id) : {}
      @steps = @step.workflow.steps.not_deleted.index_by { |step| step.id.to_s }
    end

    def replacement(ref)
      return missing(ref) unless ref.valid?

      case ref.type
      when "asset" then (asset = @assets[ref.id]) ? "`#{asset_path(asset)}`" : missing(ref)
      when "mcp" then (server = @servers[ref.id]) ? %(the "#{server.name}" MCP server) : missing(ref)
      when "step" then (step = @steps[ref.id]) ? %(session "#{step.name}") : missing(ref)
      when "output" then output_path(ref)
      when "tool" then (tool = @tools[ref.id]) ? "the `#{tool.name}` tool" : missing(ref)
      when "skill" then (skill = @skills[ref.id]) ? skill_name(skill) : missing(ref)
      when "config_item"
        (item = @config_items[ref.id]) ? "the `#{item.name}` config item (read it with `get_config_item`)" : missing(ref)
      end
    end

    # A runtime that installs skills as files finds one by its name; the
    # context file lists it by title.
    def skill_name(skill)
      title = skill.title.presence
      title && title != skill.name ? %(the "#{title}" skill (`#{skill.name}`)) : "the `#{skill.name}` skill"
    end

    # The producing step writes the file; every later step finds the copy
    # WorkflowStepStrategy#inject_prior_step_outputs put in its assets.
    def output_path(ref)
      producer = @steps[ref.id]
      name = DataFlow::AssetSpec.normalize_name(ref.name)
      return missing(ref) unless producer&.output_specs&.any? { |spec| spec.plain? && spec.name == name }

      dir = producer.id == @step.id ? Asset::OUTPUT_DIR : Asset::CONTAINER_DIR
      "`#{dir}/#{name}`"
    end

    def asset_path(asset)
      "#{Asset::CONTAINER_DIR}/#{[ asset.folder.presence, asset.name ].compact.join('/')}"
    end

    def missing(ref) = "[missing reference: #{ref.text.delete('{}')}]"
  end
end
