# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Workflows
        class AggregatesController < Workflows::ApplicationController
          STEP_FIELDS = [
            :id, :key, :name, :instructions, :kind, :agent_id, :budget_cents, :allow_non_interactive, :skip_policy, :on_failure,
            :max_retries, :bmad_enabled, :required_agent_runtime, :preferred_model, :reasoning_effort,
            { kind_config: KIND_CONFIG_FIELDS,
              canvas_position: %i[x y],
              input_asset_specs: %i[name asset_type required],
              output_asset_specs: %i[name asset_type required name_pattern],
              tool_ids: [], mcp_server_ids: [], skill_ids: [], asset_ids: [], repository_ids: [],
              config_item_ids: [], aws_oidc_role_ids: [], integration_ids: [], depends_on_step_ids: [],
              sub_steps: %i[id name instructions required] }
          ].freeze

          RAW_STEP_KEYS = %w[budget_cents composite port_bindings branch_dependencies].freeze

          class << self
            # Also how DraftsController#create reads the aggregate a draft starts from.
            def permitted(params)
              raw = params.require(:aggregate)
              permitted = raw.permit(:name, :description, :runner_id, :budget_cents, config: {}, steps: STEP_FIELDS).to_h
              permitted["budget_cents"] = unsafe(raw["budget_cents"]) if raw.key?("budget_cents")
              raw_steps = raw[:steps].is_a?(Array) ? raw[:steps] : []
              RAW_STEP_KEYS.each do |key|
                sent_values = raw_steps.filter_map { |s| raw_entry(s, key) }
                Array(permitted["steps"]).each do |step|
                  identity = (step["key"].presence || step["id"]).to_s
                  sent = sent_values.find { |entry| entry[0] == identity }
                  step[key] = sent[1] if sent
                end
              end
              self::NULLABLE_STEP_KEYS.each do |key|
                cleared = raw_steps.filter_map { |s| null_identity(s, key) }
                Array(permitted["steps"]).each do |step|
                  step[key] = nil if cleared.include?((step["key"].presence || step["id"]).to_s)
                end
              end
              permitted
            end

            private

            def null_identity(raw_step, key)
              return unless raw_step.respond_to?(:key?) && raw_step.key?(key) && raw_step[key].nil?

              (raw_step["key"].presence || raw_step["id"].presence)&.to_s
            end

            def raw_entry(raw_step, key)
              return unless raw_step.respond_to?(:key?) && raw_step.key?(key)

              identity = (raw_step["key"].presence || raw_step["id"].presence)&.to_s
              [ identity, unsafe(raw_step[key]) ] if identity
            end

            def unsafe(value)
              value.respond_to?(:to_unsafe_h) ? value.to_unsafe_h : value
            end
          end

          def update
            workflow = current_workflow
            payload = aggregate_params
            WorkflowAggregateSave.new(workflow, payload).validate!
            version = Versions.save!(workflow, actor: version_actor, base_version: params.require(:base_version)) do
              WorkflowAggregateSave.new(workflow, payload).apply!
            end
            workflow.reload

            render json: {
              workflow: WorkflowResource.new(workflow).to_h,
              steps: workflow.steps.not_deleted.includes(:sub_steps, :resource_links).map { |s| StepResource.new(s).to_h },
              currentVersionNumber: workflow.current_version_number,
              versionCreated: version.present?,
              issues: DataFlow::Check.for_workflow(workflow, project: current_project, **Triggers::OutputCatalog.check_options(workflow)).issues.map(&:as_json)
            }
          rescue WorkflowAggregateSave::Invalid => e
            render json: { errors: [ e.message ] }, status: :unprocessable_entity
          end

          def check
            payload = aggregate_params
            config = current_workflow.linked_config.merge(payload["config"].to_h)
            issues = DataFlow::Check.for_payload(current_workflow, payload, project: current_project,
                                                  **Triggers::OutputCatalog.check_options(current_workflow, config: config)).issues
            render json: { issues: issues.map(&:as_json) }
          end

          private

          def aggregate_params
            self.class.permitted(params)
          end
        end
      end
    end
  end
end
