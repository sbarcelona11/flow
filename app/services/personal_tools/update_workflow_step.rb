# frozen_string_literal: true

module PersonalTools
  class UpdateWorkflowStep < Base
    tool do
      display_name "Update Workflow Step"
      description "Update a workflow step's fields (name, instructions, agent, runtime, preferred model, " \
                  "reasoning effort, tools, skills, config items, AWS roles, deps, BMAD, repositories, assets, " \
                  "input and output file specs, " \
                  "failure action, retry count, skip policy, budget cap). " \
                  "Read the step with get_workflow_step first — every id list here replaces the current one."
      audience :user
      tags :workflows
      param :project_id, type: :integer, description: "Project id.", required: true
      param :workflow_id, type: :integer, description: "Workflow id.", required: true
      param :step_id, type: :integer, description: "Step id.", required: true
      param :name, type: :string, description: "Updated name."
      param :instructions, type: :string, description: "Updated instructions (markdown)."
      param :agent_id, type: :integer, description: "Agent id to run this step."
      runtime = param :required_agent_runtime, type: :string,
                      description: "Runtime required for this step. Pass null to restore normal runtime resolution; " \
                                   "a step with a reasoning effort refuses that, so pass reasoning_effort: null with it.",
                      enum: Step::SUPPORTED_AGENT_RUNTIMES + [ nil ]
      runtime["type"] = %w[string null]
      model = param :preferred_model, type: :string,
                    description: "Model the step's CLI runs on. Pass null for the credential's default model; " \
                                 "a step with a reasoning effort refuses that, so pass reasoning_effort: null with " \
                                 "it. Set it together with reasoning_effort to change both at once."
      model["type"] = %w[string null]
      model["pattern"] = Step::MODEL_ID_JSON_PATTERN
      effort = param :reasoning_effort, type: :string,
                     description: "Reasoning effort the step's CLI runs at. Pass null for the CLI's default. " \
                                  "A level needs both required_agent_runtime and preferred_model set; without " \
                                  "either it is refused. Only the levels that runtime takes for that model are " \
                                  "accepted.",
                     enum: AgentRuntime.reasoning_effort_levels + [ nil ]
      effort["type"] = %w[string null]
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
            description: "Repository ids cloned for this step. Replaces the whole list.",
            items: { type: "integer" }
      param :asset_ids, type: :array,
            description: "Asset ids mounted for this step. Replaces the whole list.",
            items: { type: "integer" }
      param :input_asset_specs, type: :array,
            description: "Expected input files. Entries are required unless marked optional. Replaces the whole list.",
            items: { type: "object", additionalProperties: false,
                     properties: { name: { type: "string" }, required: { type: "boolean" },
                                   asset_type: { type: "string" } } }
      param :output_asset_specs, type: :array,
            description: "Expected output files or globs under /workspace/outputs. Replaces the whole list.",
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
                         "that takes a record, and nothing starts when the list is longer than max_items. Replaces the whole object, " \
                         "except that an approval keeps its current allow_edit, max_revisions, reviewers and notify when you omit them."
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
            description: "Step ids this step depends on. " \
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
                               "Pass null to remove the cap. Agent and action steps only; approval and wait steps spend nothing and drop it."
      cap["type"] = %w[integer null]
      cap["minimum"] = 1
      cap["maximum"] = Budgets::MAX_CENTS
      param :base_version, type: :integer, description: "The workflow version you read (current_version_number). A newer one means someone else saved since, and the change is refused."
    end

    UPDATABLE = %i[
      name instructions agent_id required_agent_runtime preferred_model reasoning_effort tool_ids skill_ids
      mcp_server_ids repository_ids asset_ids input_asset_specs output_asset_specs on_failure max_retries skip_policy
      kind kind_config config_item_ids aws_oidc_role_ids integration_ids depends_on_step_ids branch_dependencies bmad_enabled
      allow_non_interactive budget_cents
    ].freeze

    def execute
      project = find_project!
      authorize!(project, :update?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)
      workflow = find_workflow!(project)
      step = find_step!(workflow)

      refusal = credential_in_action_arguments
      return error(refusal) if refusal

      attrs = UPDATABLE.each_with_object({}) { |k, h| h[k] = params[k] if params.key?(k) }
      return error("No fields to update") if attrs.empty?

      keep_approval_edit_settings(step, attrs)

      Versions.save!(workflow, actor: version_actor, base_version: base_version) { step.update!(attrs) }
      success(id: step.id, name: step.name, updated_fields: attrs.keys.map(&:to_s))
    rescue ActiveRecord::RecordInvalid => e
      error("Failed to update step: #{e.message}")
    end

    private

    # kind_config replaces the whole object; allow_edit, max_revisions and the reviewers are
    # not what a caller editing the timeout means to reset.
    def keep_approval_edit_settings(step, attrs)
      new_config = attrs[:kind_config]
      return unless new_config.respond_to?(:to_h) && step.kind_approval? && (attrs[:kind] || step.kind).to_s == "approval"

      config = new_config.to_h.stringify_keys
      %w[allow_edit max_revisions reviewers notify].each { |key| config[key] = step.kind_config[key] unless config.key?(key) }
      attrs[:kind_config] = config
    end
  end
end
