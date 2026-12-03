# frozen_string_literal: true

module PersonalTools
  class CreateWorkflowStep < Base
    tool do
      display_name "Create Workflow Step"
      description "Add a step to a workflow, wiring included. Steps run in position order unless dependencies say otherwise."
      audience :user
      tags :workflows
      param :project_id, type: :integer, description: "Project id.", required: true
      param :workflow_id, type: :integer, description: "Workflow id.", required: true
      param :name, type: :string, description: "Step name.", required: true
      param :instructions, type: :string, description: "Task-specific instructions (markdown)."
      param :agent_id, type: :integer, description: "Agent id to run this step."
      runtime = param :required_agent_runtime, type: :string,
                      description: "Runtime required for this step. Omit or pass null to use normal runtime resolution.",
                      enum: Step::SUPPORTED_AGENT_RUNTIMES + [ nil ]
      runtime["type"] = %w[string null]
      model = param :preferred_model, type: :string,
                    description: "Model the step's CLI runs on. Omit or pass null for the credential's default " \
                                 "model. A reasoning effort needs a model set here, and is checked against it."
      model["type"] = %w[string null]
      model["pattern"] = Step::MODEL_ID_JSON_PATTERN
      effort = param :reasoning_effort, type: :string,
                     description: "Reasoning effort the step's CLI runs at. Omit or pass null for the CLI's " \
                                  "default. A level needs both required_agent_runtime and preferred_model set; " \
                                  "without either it is refused. Only the levels that runtime takes for that " \
                                  "model are accepted; see the runtime registry for which those are.",
                     enum: AgentRuntime.reasoning_effort_levels + [ nil ]
      effort["type"] = %w[string null]
      param :position, type: :integer, description: "0-based position; auto-assigned if omitted."
      param :tool_ids, type: :array,
            description: "Tool ids available in this step. Replaces the whole list — read the current value " \
                         "with get_workflow_step first.",
            items: { type: "integer" }
      param :skill_ids, type: :array,
            description: "Skill ids injected into context. Replaces the whole list — read the current value " \
                         "with get_workflow_step first.",
            items: { type: "integer" }
      param :mcp_server_ids, type: :array,
            description: "MCP server ids. Replaces the whole list — read the current value with " \
                         "get_workflow_step first.",
            items: { type: "integer" }
      param :repository_ids, type: :array,
            description: "Repository ids cloned for this step.",
            items: { type: "integer" }
      param :asset_ids, type: :array,
            description: "Asset ids mounted for this step.",
            items: { type: "integer" }
      param :input_asset_specs, type: :array,
            description: "Expected input files. Entries are required unless marked optional.",
            items: { type: "object", additionalProperties: false,
                     properties: { name: { type: "string" }, required: { type: "boolean" },
                                   asset_type: { type: "string" } } }
      param :output_asset_specs, type: :array,
            description: "Expected output files or globs under /workspace/outputs.",
            items: { type: "object", additionalProperties: false,
                     properties: { name: { type: "string" }, required: { type: "boolean" },
                                   asset_type: { type: "string" }, name_pattern: { type: "string" },
                                   min_size: { type: "integer" },
                                   required_sections: { type: "array", items: { type: "string" } } } }
      param :on_failure, type: :string, description: "Action when the step fails.", enum: Step.on_failure.values
      param(:max_retries, type: :integer,
            description: "How many times a failed step starts again when on_failure is retry. " \
                         "With retry, 0 is saved as 1.")
        .merge!("minimum" => 0, "maximum" => Step::MAX_RETRIES)
      param :kind, type: :string, description: "What the step does: agent runs an agent, approval waits for a person to approve, wait pauses the run, " \
                         "run_workflow runs another workflow of the project once as a child run.", enum: Step::KINDS
      param :kind_config, type: :object,
            description: "Settings of an approval step (timeout_seconds, on_timeout fail|skip, allow_edit true|false " \
                         "to let the approver edit the output, max_revisions 0 to 5 for how many times the approver can send " \
                         "the one agent step it follows back for another version, reviewers a list of {type: user|team, id} " \
                         "naming who decides it, notify false to not email them) or a wait step " \
                         "(exactly one of delay_seconds or until_context_key). " \
                         "An action step takes target transform (Transform data), http_request (Read a URL) or condition (Condition: " \
                         "expression and arguments give true or false, and steps on its then or else branch say so in branch_dependencies); all are reads, " \
                         "so their effect is read. A run_workflow step takes workflow_id (an active workflow of this project that is not a draft; " \
                         "never this workflow or one that runs it), inputs ({\"<run input name>\": {literal|context|output}} for the inputs " \
                         "the workflow declares) and collect (up to 20 {step_key: the body step's id as text, output_name} files to hand " \
                         "on, saved under output_name, default run); it needs Logic nodes enabled, and the workflow it runs can't be " \
                         "nested more than two levels. for_each ({items: {output: {step, file}} for a .json file of an earlier step, or {context: key}, " \
                         "item_key an optional JMESPath naming each item, max_items 1 to 100 default 25, max_parallel 1 to 10 default 3, " \
                         "on_item_failure continue|fail_fast}) runs the workflow once per item; the workflow needs a run input named item " \
                         "that takes a record, and nothing starts when the list is longer than max_items. Replaces the whole object."
      param :skip_policy, type: :string, description: "When to skip this step.", enum: Step.skip_policy.values
      param :config_item_ids, type: :array,
            description: "Config item ids (secrets / environment variables) this step's agent may read with " \
                         "get_config_item. Attach a credential here instead of writing it into the " \
                         "instructions. Replaces the whole list — read the current value with " \
                         "get_workflow_step first.",
            items: { type: "integer" }
      param :aws_oidc_role_ids, type: :array,
            description: "AWS role ids (list_aws_oidc_roles) from the project's AWS integration this step may assume, each " \
                         "a named profile in the step's ~/.aws/config. An AWS role is production access: " \
                         "attach only the roles this step needs. Replaces the whole list — read the " \
                         "current value with get_workflow_step first.",
            items: { type: "integer" }
      param :integration_ids, type: :array,
            description: "Integration ids (list_integrations) of Coder, Slack or Teams this step may act through, " \
                         "in addition to the workflow's own list. An integration is access to an external account: attach " \
                         "only what this step needs. Replaces the whole list — read the current value with " \
                         "get_workflow_step first.",
            items: { type: "integer" }
      param :depends_on_step_ids, type: :array,
            description: "Step ids this step depends on; they must already exist. " \
                         "The /workspace/outputs files of these steps, and of every step they run after, are copied " \
                         "into this step's /workspace/assets. " \
                         "Replaces the whole list — read the current value with get_workflow_step first.",
            items: { type: "integer" }
      branches = param :branch_dependencies, type: :object,
                       description: "Which branch of a Condition step this step runs on, as {\"<condition step id>\": \"then\" | \"else\"}. " \
                                    "Each key must also be in depends_on_step_ids. Replaces the whole object; pass null to clear it. " \
                                    "Needs Logic nodes enabled for the company."
      branches["type"] = %w[object null]
      branches["additionalProperties"] = { "type" => "string", "enum" => Step::BRANCHES }
      param :bmad_enabled, type: :boolean, description: "Run this step with the BMAD method enabled."
      param :allow_non_interactive, type: :boolean, description: "Allow this step to run without a human in the loop."
      cap = param :budget_cents, type: :integer,
                  description: "Spend cap for this step in US cents, across all its attempts in a run (1 to #{Budgets::MAX_CENTS}). " \
                               "Omit or pass null for no cap. Agent and action steps only; approval and wait steps spend nothing and drop it."
      cap["type"] = %w[integer null]
      cap["minimum"] = 1
      cap["maximum"] = Budgets::MAX_CENTS
      param :base_version, type: :integer, description: "The workflow version you read (current_version_number). A newer one means someone else saved since, and the change is refused."
    end

    OPTIONAL = %i[required_agent_runtime preferred_model reasoning_effort tool_ids skill_ids mcp_server_ids
                repository_ids asset_ids input_asset_specs output_asset_specs on_failure max_retries skip_policy
                kind kind_config config_item_ids aws_oidc_role_ids integration_ids depends_on_step_ids branch_dependencies
                bmad_enabled allow_non_interactive budget_cents].freeze

    def execute
      project = find_project!
      authorize!(project, :update?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)
      refusal = credential_in_action_arguments
      return error(refusal) if refusal

      workflow = Workflow.editable_for_project(project).find_by(id: params[:workflow_id])
      return error("Workflow not found in this project") unless workflow

      position = params[:position] || (workflow.steps.maximum(:position).to_i + 1)
      step = nil
      Versions.save!(workflow, actor: version_actor, base_version: base_version) do
        step = workflow.steps.create!(
          { name: params[:name], position: position,
            instructions: params[:instructions], agent_id: params[:agent_id] }.merge(wiring)
        )
      end
      success(id: step.id, workflow_id: workflow.id, name: step.name, position: step.position,
              tool_ids: step.tool_ids, skill_ids: step.skill_ids, mcp_server_ids: step.mcp_server_ids,
              repository_ids: step.repository_ids, asset_ids: step.asset_ids,
              input_asset_specs: step.input_asset_specs, output_asset_specs: step.output_asset_specs,
              on_failure: step.on_failure.to_s, max_retries: step.max_retries, skip_policy: step.skip_policy.to_s,
              kind: step.kind.to_s, kind_config: step.kind_config,
              config_item_ids: step.config_item_ids, aws_oidc_role_ids: step.aws_oidc_role_ids,
              integration_ids: step.integration_ids,
              depends_on_step_ids: step.depends_on_step_ids, branch_dependencies: step.branch_dependencies, bmad_enabled: step.bmad_enabled,
              allow_non_interactive: step.allow_non_interactive,
              required_agent_runtime: step.required_agent_runtime, preferred_model: step.preferred_model,
              reasoning_effort: step.reasoning_effort, budget_cents: step.budget_cents)
    rescue ActiveRecord::RecordInvalid => e
      error("Failed to create step: #{e.message}")
    end

    private

    def wiring
      OPTIONAL.each_with_object({}) { |k, h| h[k] = params[k] if params.key?(k) }
    end
  end
end
