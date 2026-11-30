# frozen_string_literal: true

module Modules
  # Moves chosen action steps of one workflow from their block to another version of the same block, as a person asked
  # (C13): nothing moves on its own when a package is upgraded. The steps take the new block's target, an effect no lower
  # than its own, and its output name when the step kept the old block's. Everything is saved as one workflow version,
  # so BlockCheck, Governance and OutputReferences refuse what no longer fits, and a refusal saves nothing.
  class StepUpgrade
    Result = Data.define(:version, :refusals) do
      def ok? = refusals.empty?
    end

    def initialize(workflow:, step_ids:, to_ref:, actor:, base_version:)
      @workflow = workflow
      @project = workflow.scope
      @step_ids = Array(step_ids).map(&:to_i).uniq
      @to_ref = to_ref.to_s
      @actor = actor
      @base_version = base_version
    end

    def call
      entry = target_block
      return refused(entry) if entry.is_a?(String)

      steps = @workflow.steps.not_deleted.where(id: @step_ids).to_a
      return refused("Choose steps of this workflow") if steps.empty? || steps.size != @step_ids.size

      problem = steps.lazy.filter_map { |step| step_problem(step) }.first
      return refused(problem) if problem

      version = Versions.save!(@workflow, actor: @actor, base_version: @base_version) do
        steps.each { |step| step.update!(kind_config: moved_config(step, entry)) }
      end
      Result.new(version: version, refusals: [])
    rescue ActiveRecord::RecordInvalid => e
      refused(*e.record.errors.full_messages.map { |message| "#{e.record.try(:name) || 'The workflow'}: #{message}" })
    end

    private

    def refused(*messages) = Result.new(version: nil, refusals: messages)

    def target_block
      entry = Registry.new(@project).block(@to_ref)
      return "#{@to_ref} can't be used: #{entry.reason}" unless entry.status == "valid"
      return "#{@to_ref} is not an action block" unless entry.executor == "action" && entry.target

      entry
    rescue Registry::Unknown
      "#{@to_ref} is not an enabled block of this project"
    end

    def step_problem(step)
      return "#{step.name} is part of a composite block; moving a composite instance is not supported yet" if step.composite.present?
      return "#{step.name} is not an action step" unless step.action?

      from = step.kind_config.to_h["block"].to_s
      namespace, slug, = Manifest.split_ref(from)
      to_namespace, to_slug, = Manifest.split_ref(@to_ref)
      return "#{step.name} does not use a block" unless namespace
      return "#{step.name} uses #{from}, not another version of #{to_namespace}/#{to_slug}" unless [ namespace, slug ] == [ to_namespace, to_slug ]

      "#{step.name} already uses #{@to_ref}" if from == @to_ref
    end

    def moved_config(step, entry)
      config = step.kind_config.to_h.deep_dup
      target = entry.target
      config.except!(*Actions::BlockCheck::IDENTITY.map(&:to_s), "target")
      config["target"] = target.type
      Actions::BlockCheck::IDENTITY.excluding(:type).each { |field| config[field.to_s] = target.public_send(field) unless target.public_send(field).nil? }
      config["effect"] = entry.effect if entry.effect && !Actions::Effect.at_least?(config["effect"], entry.effect)
      config["output_name"] = output_name(config, step, entry)
      config["block"] = @to_ref
      config
    end

    # A step named after the old block's out port (`<port>.json`, or `<port>.png` for an image block) takes the new
    # block's file name, so a block that gained a file operation moves to `<port>.png`; any other name stays, and
    # BlockCheck says whether it still fits.
    def output_name(config, step, entry)
      name = config["output_name"]
      old_port = old_out_port(step)
      new_name = BlockOutput.file_name(entry)
      named_after_old_port = name != old_port && BlockOutput.port_of(name) == old_port
      named_after_old_port && new_name ? new_name : name
    end

    def old_out_port(step)
      namespace, slug, version = Manifest.split_ref(step.kind_config.to_h["block"])
      manifest = ModuleDefinition.for_project(@project).where(kind: "block").find_by(namespace: namespace, slug: slug, version: version)&.manifest
      manifest.to_h.dig("ports", "out").to_h.keys.first
    end
  end
end
