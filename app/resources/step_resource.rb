# frozen_string_literal: true

class StepResource < ApplicationResource
  KIND_TYPE = "'agent' | 'approval' | 'wait' | 'action' | 'run_workflow'"
  KIND_CONFIG_TYPE = "{ timeoutSeconds?: number; onTimeout?: 'fail' | 'skip'; allowEdit?: boolean; maxRevisions?: number; reviewers?: { type: 'user' | 'team'; id: number }[]; notify?: boolean; delaySeconds?: number; untilContextKey?: string; " \
                     "target?: 'mcp_tool' | 'wrapper' | 'rest_operation' | 'transform' | 'http_request' | 'condition'; mcpServerId?: number; tool?: string; toolId?: number; " \
                     "apiOperationId?: number; " \
                     "arguments?: Record<string, unknown>; effect?: 'read' | 'write' | 'send' | 'irreversible'; outputName?: string; block?: string; " \
                     "expression?: string; outputFormat?: 'json' | 'text'; method?: 'GET'; secretId?: number; secretHeader?: string; " \
                     "secretPrefix?: string; maxBytes?: number; workflowId?: number; budgetCents?: number; " \
                     "inputs?: Record<string, { literal?: string; output?: { step: number | string; file: string }; context?: string }>; " \
                     "collect?: { stepKey: string; outputName: string }[]; " \
                     "forEach?: { items: { output?: { step: number | string; file: string }; context?: string }; itemKey?: string; maxItems?: number; maxParallel?: number; onItemFailure?: 'continue' | 'fail_fast' } }"

  # `arguments` are named by the tool and `inputs` by the body's run inputs: they leave verbatim, not camelized.
  def self.kind_config_for(config)
    config = (config || {}).to_h
    config = config.merge("arguments" => DeepKeyCamelizer.verbatim(config["arguments"])) if config["arguments"].is_a?(Hash)
    config = config.merge(DeepKeyCamelizer::PRESERVE_MARKER => [ "inputs" ]) if config["inputs"].is_a?(Hash)
    config
  end

  attributes :id, :name, :instructions, :position,
             :allow_non_interactive, :skip_policy, :on_failure, :max_retries,
             :bmad_enabled, :preferred_model, :reasoning_effort,
             :created_at, :updated_at

  typelize KIND_TYPE
  attribute :kind do |step|
    step.kind.to_s
  end

  typelize KIND_CONFIG_TYPE
  attribute :kind_config do |step|
    StepResource.kind_config_for(step.kind_config)
  end

  typelize "number | null"
  attribute :budget_cents do |step|
    step.budget_cents
  end

  typelize "{ x: number; y: number } | null"
  attribute :canvas_position do |step|
    step.canvas_position
  end

  typelize "{ ref: string; instance: string; node: string } | null"
  attribute :composite do |step|
    step.composite
  end

  typelize "Record<string, { literal?: string; output?: { step: number | string; file: string }; context?: string; creates_dependency?: boolean }> | null"
  attribute :port_bindings do |step|
    DeepKeyCamelizer.verbatim(step.port_bindings) unless step.port_bindings.nil?
  end

  typelize "Record<string, 'then' | 'else'> | null"
  attribute :branch_dependencies do |step|
    DeepKeyCamelizer.verbatim(step.branch_dependencies) unless step.branch_dependencies.nil?
  end

  typelize "'read' | 'write' | 'send' | 'irreversible' | null"
  attribute :derived_effect, &:derived_effect

  typelize "number[]"
  attribute :repository_ids do |step|
    step.repository_ids || []
  end

  typelize "number[]"
  attribute :depends_on_step_ids do |step|
    step.depends_on_step_ids || []
  end

  typelize "Array<{ name: string; assetType: string; required: boolean }>"
  attribute :input_asset_specs do |step|
    val = step.input_asset_specs
    val.is_a?(String) ? JSON.parse(val) : (val || [])
  end

  typelize "Array<{ name: string; assetType: string; required: boolean; namePattern?: string | null }>"
  attribute :output_asset_specs do |step|
    val = step.output_asset_specs
    val.is_a?(String) ? JSON.parse(val) : (val || [])
  end

  attribute :agent_id do |step|
    step.agent_id
  end

  attribute :required_agent_runtime do |step|
    step.required_agent_runtime
  end

  typelize "number[]"
  attribute :tool_ids do |step|
    step.tool_ids || []
  end

  typelize "number[]"
  attribute :mcp_server_ids do |step|
    step.mcp_server_ids || []
  end

  typelize "number[]"
  attribute :skill_ids do |step|
    step.skill_ids || []
  end

  typelize "number[]"
  attribute :config_item_ids do |step|
    step.config_item_ids || []
  end

  typelize "number[]"
  attribute :aws_oidc_role_ids do |step|
    step.aws_oidc_role_ids || []
  end

  typelize "number[]"
  attribute :integration_ids do |step|
    step.integration_ids || []
  end

  typelize "number[]"
  attribute :asset_ids do |step|
    step.asset_ids || []
  end

  typelize "SubStep[]"
  attribute :sub_steps do |step|
    step.sub_steps.select { |ss| ss.deleted_at.nil? }.map do |ss|
      SubStepResource.new(ss).to_h
    end
  end
end
