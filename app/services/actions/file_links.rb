# frozen_string_literal: true

module Actions
  # An action argument `{"$link": "{{output:<step>:<file>}}" | "{{asset:<id>}}", "ttl_seconds"?: n, "purpose"?: "..."}`.
  # The pipeline sends a freshly minted public URL in its place. The URL is a bearer credential, so it only exists in
  # the arguments handed to the transport: everything stored (the digest, the job's kind_config) holds a placeholder.
  module FileLinks
    KEY = "$link"
    OPTIONS = %w[ttl_seconds purpose].freeze
    TOKEN_TYPES = %w[output asset].freeze
    MAX_LINKS = 10

    Pending = Data.define(:placeholder, :target, :ttl, :purpose)

    class MintFailed < StandardError; end

    module_function

    def link?(value) = value.is_a?(Hash) && value.key?(KEY)

    def errors(arguments)
      links = each_link(arguments).to_a
      too_many = links.size > MAX_LINKS ? [ "arguments can hold at most #{MAX_LINKS} file links" ] : []
      too_many + links.flat_map { |link| link_errors(link) }.uniq
    end

    def references(arguments)
      each_link(arguments).flat_map { |link| InstructionReferences.scan(link[KEY]) if link[KEY].is_a?(String) }.compact
    end

    # Resolves what each link points at without minting anything, so a step that is refused or queued creates no token.
    def prepare(arguments, workflow_run:, project:)
      pending = []
      prepared = replace_links(arguments) do |link|
        entry = Pending.new(placeholder: placeholder(pending.size + 1), target: target_of(link[KEY], workflow_run, project),
                            ttl: link["ttl_seconds"], purpose: link["purpose"])
        pending << entry
        entry.placeholder
      end
      [ prepared, pending ]
    end

    def mint!(arguments, pending, step_run:)
      return arguments if pending.empty?

      urls = pending.to_h { |entry| [ entry.placeholder, mint_url(entry, step_run) ] }
      OutputInputs.map_strings(arguments) { |text| urls.fetch(text, text) }
    rescue ActiveRecord::ActiveRecordError => e
      revoke(step_run)
      raise MintFailed, "A file link could not be created (#{e.class.name.demodulize})."
    end

    def revoke(step_run) = AssetLink.revoke_all!(AssetLink.where(step_run: step_run))

    def each_link(value, &block)
      return enum_for(:each_link, value) unless block

      case value
      when Hash then link?(value) ? yield(value) : value.each_value { |item| each_link(item, &block) }
      when Array then value.each { |item| each_link(item, &block) }
      end
    end

    def replace_links(value, &block)
      case value
      when Hash then link?(value) ? yield(value) : value.transform_values { |item| replace_links(item, &block) }
      when Array then value.map { |item| replace_links(item, &block) }
      else value
      end
    end

    def link_errors(link)
      errors = []
      errors << "a file link can only have #{([ KEY ] + OPTIONS).join(', ')}" if (link.keys - [ KEY ] - OPTIONS).any?
      errors << "a file link must name exactly one file: a {{output:step:file}} or {{asset:id}} reference" unless whole_token(link[KEY])
      errors.concat(option_errors(link))
    end

    def option_errors(link)
      errors = []
      if link.key?("ttl_seconds")
        ttl = link["ttl_seconds"]
        range = AssetLink::MIN_TTL.to_i..AssetLink::MAX_TTL.to_i
        errors << "a file link's ttl_seconds must be a whole number from #{range.min} to #{range.max}" unless ttl.is_a?(Integer) && range.cover?(ttl)
      end
      if link.key?("purpose")
        purpose = link["purpose"]
        valid = purpose.is_a?(String) && purpose.present? && purpose.length <= AssetLink::PURPOSE_MAX
        errors << "a file link's purpose must be text of at most #{AssetLink::PURPOSE_MAX} characters" unless valid
      end
      errors
    end

    def whole_token(value)
      return unless value.is_a?(String)

      refs = InstructionReferences.scan(value)
      refs.one? && refs.first.text == value && refs.first.valid? && TOKEN_TYPES.include?(refs.first.type) && refs.first
    end

    def placeholder(number) = "https://#{Settings.domain}/l/pending-#{number}"

    def default_purpose(step_run) = "#{step_run.workflow_run.workflow.name} · #{step_run.step.name}"

    def target_of(token, workflow_run, project)
      ref = whole_token(token) || raise(Arguments::Unavailable.new(InstructionReferences::Ref.new(type: "output", id: nil, name: nil, text: token.to_s),
                                                                   "the reference can't be read"))
      ref.type == "asset" ? asset_target(ref, project) : output_target(ref, workflow_run)
    end

    def asset_target(ref, project)
      asset = Asset.accessible_from_project(project).find_by(id: ref.id)
      raise Arguments::Unavailable.new(ref, "the file was deleted or is not an active file of this project") unless asset

      asset
    end

    def output_target(ref, workflow_run)
      asset, reason = OutputInputs.find_asset(workflow_run, ref)
      raise Arguments::Unavailable.new(ref, reason) unless asset

      asset
    end

    def mint_url(entry, step_run)
      _link, url = AssetLink.mint!(target: entry.target, purpose: entry.purpose.presence || default_purpose(step_run), ttl: entry.ttl, step_run: step_run,
                                   created_by: step_run.workflow_run.user)
      url
    end

    private_class_method :each_link, :replace_links, :link_errors, :option_errors, :whole_token, :placeholder, :default_purpose,
                         :target_of, :asset_target, :output_target, :mint_url
  end
end
