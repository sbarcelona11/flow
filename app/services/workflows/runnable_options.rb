# frozen_string_literal: true

module Workflows
  # The workflows a Run a workflow node in `workflow` can pick: the project's own active workflows (never a draft, never
  # the workflow itself or the live one a draft belongs to), each with what the node needs to map its inputs and pick its
  # outputs. The server still refuses a pick it does not accept on save; this only keeps the picker to what can be chosen.
  module RunnableOptions
    LIMIT = 100
    TEXT_EXTENSIONS = %w[.md .txt].freeze

    Option = Data.define(:id, :name, :inputs, :outputs, :effect, :estimate)
    Output = Data.define(:step_key, :step_name, :output_name, :type)

    module_function

    def for(project, workflow)
      excluded = [ workflow.id, workflow.draft_of_id ].compact
      project.workflows.active.not_drafts.where.not(id: excluded).order(:name, :id).limit(LIMIT).map { |body| option(body) }
    end

    def option(body)
      estimate = BodyEstimate.of(body)
      Option.new(id: body.id, name: body.name, inputs: RunInputs.declared(body).map(&:to_h), outputs: outputs(body),
                 effect: estimate[:effect], estimate: estimate.slice(:cents, :agents))
    end

    def outputs(body)
      body.steps.not_deleted.order(:position, :id).flat_map do |step|
        step.output_specs.select(&:plain?).map do |spec|
          Output.new(step_key: step.id.to_s, step_name: step.name, output_name: spec.name, type: type_of(spec.name))
        end
      end
    end

    def type_of(name)
      TEXT_EXTENSIONS.include?(File.extname(name).downcase) ? Modules::PortTypes::STRING : Modules::PortTypes::FILE
    end
  end
end
