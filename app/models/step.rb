# frozen_string_literal: true

class Step < ApplicationRecord
  extend Enumerize
  include ProjectOwnedReferences
  include DecodesHtmlEntities
  include ResourceLists
  include BudgetCapped

  SUPPORTED_AGENT_RUNTIMES = CompanyMembership::AVAILABLE_AGENTS
  MODEL_ID_FORMAT = /\A[a-z0-9][a-z0-9._:-]*\z/
  # MODEL_ID_FORMAT as a JSON Schema pattern, for the MCP tools that take a model.
  MODEL_ID_JSON_PATTERN = "^[a-z0-9][a-z0-9._:-]*$"
  MAX_RETRIES = 10
  CANVAS_POSITION_LIMIT = 100_000
  COMPOSITE_KEYS = %w[ref instance node].freeze
  COMPOSITE_INSTANCE = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
  COMPOSITE_NODE = /\A[a-z][a-z0-9_]{0,63}\z/
  KINDS = %w[agent approval wait action run_workflow].freeze
  CONTROL_KINDS = %w[approval wait].freeze
  # Below TemporalWorkflowRegistry::RUN_TIMEOUT (7 days), so the gate ends before the server ends its run.
  CONTROL_STEP_MAX_SECONDS = 518_400
  APPROVAL_TIMEOUT_SECONDS = 60..CONTROL_STEP_MAX_SECONDS
  APPROVAL_DEFAULT_TIMEOUT_SECONDS = 86_400
  APPROVAL_ON_TIMEOUT = %w[fail skip].freeze
  APPROVAL_MAX_REVISIONS = 0..5
  APPROVAL_REVIEWERS_MAX = 20
  APPROVAL_REVIEWER_TYPES = %w[user team].freeze
  WAIT_DELAY_SECONDS = 1..CONTROL_STEP_MAX_SECONDS
  ACTION_EFFECTS = %w[read write send irreversible].freeze
  ACTION_TARGETS = %w[mcp_tool wrapper rest_operation transform http_request condition].freeze
  BRANCHES = %w[then else].freeze
  BRANCH_DEPENDENCIES_MAX = 20
  ACTION_CONFIG_KEYS = %w[target mcp_server_id tool tool_id api_operation_id arguments effect output_name block
                          expression output_format method secret_id secret_header secret_prefix timeout_seconds max_bytes].freeze
  APPROVAL_CONFIG_KEYS = %w[timeout_seconds on_timeout allow_edit max_revisions reviewers notify].freeze
  APPROVAL_CONFIG_DEFAULTS = { "timeout_seconds" => APPROVAL_DEFAULT_TIMEOUT_SECONDS, "on_timeout" => "fail", "allow_edit" => false,
                               "max_revisions" => 0 }.freeze
  WAIT_CONFIG_KEYS = %w[delay_seconds until_context_key].freeze
  RUN_WORKFLOW_CONFIG_KEYS = %w[workflow_id inputs collect budget_cents output_name for_each].freeze
  RUN_WORKFLOW_DEFAULT_OUTPUT_NAME = "run"
  RUN_WORKFLOW_COLLECT_MAX = 20
  FOR_EACH_MAX_ITEMS = 100
  FOR_EACH_DEFAULT_ITEMS = 25
  FOR_EACH_MAX_PARALLEL = 10
  FOR_EACH_DEFAULT_PARALLEL = 3
  KIND_CONFIG_KEYS = (ACTION_CONFIG_KEYS + APPROVAL_CONFIG_KEYS + WAIT_CONFIG_KEYS + RUN_WORKFLOW_CONFIG_KEYS).uniq.freeze
  HTTP_REQUEST_KEYS = %w[method secret_id secret_header secret_prefix timeout_seconds max_bytes].freeze
  HTTP_REQUEST_DEFAULT_TIMEOUT_SECONDS = 30
  HTTP_REQUEST_DEFAULT_MAX_BYTES = 1_048_576
  TRANSFORM_FORMATS = %w[json text].freeze
  TRANSFORM_INPUTS_MAX = 20
  CONDITION_EXPRESSION_MAX_BYTES = 4096
  TRANSFORM_INPUT_NAME = /\A[a-z][a-z0-9_]{0,63}\z/
  ACTION_DEFAULT_OUTPUT_NAME = "result.json"
  CONDITION_DEFAULT_OUTPUT_NAME = "condition.json"
  ACTION_ARGUMENTS_MAX_BYTES = 64.kilobytes
  ACTION_BLOCK_MAX_LENGTH = 128
  ACTION_OUTPUT_MAX_BYTES = 10 * 1024 * 1024
  ACTION_OUTPUT_INPUT_MAX_BYTES = 1.megabyte
  ACTION_ARGUMENT_STRING_MAX_BYTES = 256.kilobytes
  ACTION_OUTPUT_REFERENCES_MAX = 20
  CONTEXT_KEY_FORMAT = /\A[a-z0-9_]+(\.[a-z0-9_]+)*\z/

  belongs_to :workflow
  belongs_to :agent, optional: true
  # On a draft's step: the step of the original workflow it was copied from.
  belongs_to :origin_step, class_name: "Step", optional: true

  has_many :step_runs, dependent: :destroy
  has_many :sub_steps, -> { order(:position) }, dependent: :destroy
  has_many :resource_links, -> { order(:position) }, class_name: "StepResourceLink", inverse_of: :step
  resource_lists :resource_links

  accepts_nested_attributes_for :sub_steps, allow_destroy: true

  enumerize :kind, in: KINDS, default: "agent", predicates: { prefix: true }
  enumerize :skip_policy, in: %i[never if_outputs_exist manual], default: :never
  enumerize :on_failure, in: %i[retry skip fail], default: :fail

  decodes_html_entities :name
  normalizes :reasoning_effort, with: ->(value) { value.to_s.strip.presence }

  validates :name, presence: true
  validates :position, presence: true, uniqueness: { scope: :workflow_id }
  validates :preferred_model, format: { with: MODEL_ID_FORMAT, message: "invalid model ID format" }, allow_nil: true
  validates :required_agent_runtime, inclusion: { in: SUPPORTED_AGENT_RUNTIMES }, allow_nil: true
  validates :max_retries, numericality: { only_integer: true, in: 0..MAX_RETRIES }
  # A level needs an explicit runtime and preferred model and must be one that pair
  # takes. Clearing either while a level is set is refused, so the caller clears the
  # level with it.
  validates :reasoning_effort, reasoning_effort: { runtime: :required_agent_runtime, model: :preferred_model }
  # What a copy, a draft or a restore takes this step's settings from: reviewers and hosts it already named are not
  # checked again, since the person or host may have left since.
  attr_accessor :inherited_kind_config

  validate :kind_config_valid
  validate :control_step_fields, if: :control?
  validate :action_steps_enabled, if: :action_target_changed?
  validate :logic_nodes_enabled, if: :condition_target_changed?
  validate :run_workflow_enabled, if: :run_workflow_changed?
  validate :action_target_valid, if: :action_target_changed?
  validate :canvas_position_valid
  validate :composite_valid
  validate :port_bindings_valid
  validate :port_binding_steps_belong_to_workflow
  validate :depends_on_step_ids_valid
  validate :branch_dependencies_valid
  validate :branch_dependencies_enabled, if: -> { branch_dependencies.present? && will_save_change_to_branch_dependencies? }
  validate :config_item_ids_belong_to_project
  validate :resource_ids_belong_to_project
  validate :instruction_references_belong_to_project

  default_scope { order(:position) }

  scope :not_deleted, -> { where(deleted_at: nil) }

  before_validation :assign_next_position, on: :create
  before_validation :normalize_kind_config
  before_validation :normalize_port_binding_steps
  before_validation :normalize_branch_dependencies
  before_validation :materialize_left_ports
  before_validation :normalize_control_step, if: :control?
  before_validation :normalize_action_step, if: :action?
  before_validation :normalize_run_workflow_step, if: :kind_run_workflow?
  before_validation :normalize_asset_specs
  before_validation :retry_at_least_once
  before_validation :round_canvas_position

  def control? = CONTROL_KINDS.include?(kind.to_s)

  def action? = kind_action?

  def approval_allow_edit? = kind_approval? && kind_config["allow_edit"] == true

  def approval_max_revisions = kind_approval? ? kind_config["max_revisions"].to_i : 0

  # The agent step a revise re-runs: the approval's one agent dependency (Approvals::RevisionRule).
  def approval_producer_step
    return unless kind_approval?

    agents = dependency_steps.select(&:kind_agent?)
    agents.first if agents.one?
  end

  def runs_session? = kind_agent?

  # What the workflow this step runs can do, shown on the node: the strictest effect among the body's steps.
  def derived_effect
    return unless kind_run_workflow?

    body = Workflows::RunWorkflowCheck.body_of(workflow, kind_config.to_h["workflow_id"])
    body && Workflows::BodyEstimate.of(body)[:effect]
  end

  def soft_delete!
    update_column(:deleted_at, Time.current)
  end

  def deleted?
    deleted_at.present?
  end

  # Always a soft delete: a version snapshot names steps by id, and a revert
  # brings one back by clearing `deleted_at` — a hard-deleted id would leave the
  # snapshot's `depends_on_step_ids` pointing at nothing.
  def destroy
    dependent = workflow.steps.not_deleted.where.not(id: id)
                        .where("depends_on_step_ids @> ?::jsonb", [ id ].to_json)
    if dependent.any?
      errors.add(:base, "Cannot delete step: #{dependent.pluck(:name).join(', ')} depend on it")
      return false
    end

    soft_delete!
    self
  end

  def dependency_steps
    return Step.none if depends_on_step_ids.blank?

    workflow.steps.not_deleted.where(id: depends_on_step_ids)
  end

  def root?
    depends_on_step_ids.blank?
  end

  # Every live step this one runs after, directly or through others, nearest first.
  def upstream_step_ids
    edges = workflow.steps.not_deleted.pluck(:id, :depends_on_step_ids).to_h
    edges[id] = depends_on_step_ids
    DataFlow::Graph.new(edges).upstream(id).map(&:to_i) & edges.keys
  end

  def input_specs = DataFlow::AssetSpec.list(input_asset_specs)

  def output_specs = DataFlow::AssetSpec.list(output_asset_specs)

  def self.ransackable_attributes(_auth_object = nil)
    %w[name position created_at updated_at]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[workflow agent sub_steps]
  end

  # The ports of the map the last validation found this step leaving (see #materialize_left_ports); nil when it kept its block.
  attr_reader :left_ports

  # Set by a caller that writes the sub-steps itself from its own specs (`WorkflowStepSync`), which then carry the ports.
  attr_writer :sub_steps_from_caller

  private

  # Appending is the server's job. A soft-deleted step keeps its position and
  # the unique (workflow_id, position) index still covers it, so the next free
  # slot has to be read from every row — a client that counts only the steps it
  # can see lands on a deleted one's number and the insert fails.
  def assign_next_position
    return if position.present?

    self.position = workflow&.steps&.maximum(:position).to_i + 1
  end

  # A step may only name config items of its workflow's own project — the ids
  # decide what `get_config_item` will decrypt for the step's session, so they
  # are never taken on trust from the request that set them.
  def config_item_ids_belong_to_project
    return unless resource_list_changed?(:config_item_ids) && config_item_ids.present?

    unless workflow&.scope_type == "Project"
      errors.add(:config_item_ids, "can only be set on a project-scoped workflow")
      return
    end

    foreign = ConfigItem.where(id: config_item_ids)
                        .where.not(scope_type: "Project", scope_id: workflow.scope_id).pluck(:id)
    return if foreign.empty?

    errors.add(:config_item_ids, "contains items outside this project: #{foreign.sort.join(', ')}")
  end

  STEP_RESOURCES = {
    tool_ids: :tools, skill_ids: :skills, mcp_server_ids: :mcp_servers,
    asset_ids: :assets, repository_ids: :repositories, aws_oidc_role_ids: :aws_oidc_roles,
    integration_ids: :integrations
  }.freeze

  def resource_ids_belong_to_project
    if workflow&.scope_type == "System"
      errors.add(:integration_ids, "cannot be set on a system workflow") if resource_list_changed?(:integration_ids) && self[:integration_ids].present?
      return
    end
    return unless workflow&.scope_type == "Project"

    if will_save_change_to_agent_id?
      validate_owned_ids(workflow.scope, :agents, :agent_id, agent_id_in_database, agent_id)
    end
    if resource_list_changed?(:integration_ids)
      validate_attachable_integrations(:integration_ids, linked_ids(:integration_ids), self[:integration_ids])
    end
    STEP_RESOURCES.each do |list, kind|
      next unless resource_list_changed?(list)

      validate_owned_ids(workflow.scope, kind, list, linked_ids(list), self[list], lenient: kind != :integrations)
    end
  end

  # Stored the way every reader parses them (DataFlow::AssetSpec): an array of
  # hashes, names without a container prefix — including the rows an older
  # builder saved as a JSON string, the next time anything saves the step.
  def normalize_asset_specs
    %w[input_asset_specs output_asset_specs].each do |column|
      next unless self[column].is_a?(String) || will_save_change_to_attribute?(column)

      self[column] = DataFlow::AssetSpec.list(self[column]).map(&:to_h)
    end
  end

  def normalize_kind_config
    config = (kind_config.is_a?(Hash) ? kind_config : {}).stringify_keys
    self.kind_config =
      case kind.to_s
      when "approval"
        normalized_approval_config(config)
      when "wait"
        config.slice(*WAIT_CONFIG_KEYS).compact
      when "action"
        normalized_action_config(config)
      when "run_workflow"
        normalized_run_workflow_config(config)
      else
        {}
      end
  end

  def normalized_run_workflow_config(config)
    normalized = config.slice(*RUN_WORKFLOW_CONFIG_KEYS).compact
    %w[inputs collect for_each].each { |key| normalized[key] = normalized[key].deep_stringify_keys if normalized[key].is_a?(Hash) }
    normalized = Workflows::ForEach.remap(normalized) { |ref| Modules::PortBindings.normalize_step(ref) }
    normalized["for_each"] = Workflows::ForEach.normalize(normalized["for_each"]) if normalized.key?("for_each")
    normalized["collect"] = normalized["collect"].map { |entry| entry.is_a?(Hash) ? entry.stringify_keys : entry } if normalized["collect"].is_a?(Array)
    normalized["output_name"] = RUN_WORKFLOW_DEFAULT_OUTPUT_NAME if normalized["output_name"].blank?
    normalized
  end

  def normalized_approval_config(config)
    kept = config.slice(*APPROVAL_CONFIG_KEYS)
    normalized = APPROVAL_CONFIG_DEFAULTS.merge(kept.slice(*APPROVAL_CONFIG_DEFAULTS.keys))
    reviewers = kept["reviewers"]
    reviewers = reviewers.uniq if reviewers.is_a?(Array)
    normalized["reviewers"] = reviewers unless reviewers.nil? || reviewers == []
    normalized["notify"] = kept["notify"] unless kept["notify"].nil? || kept["notify"] == true
    (APPROVAL_CONFIG_KEYS - APPROVAL_CONFIG_DEFAULTS.keys - %w[reviewers notify]).each do |key|
      normalized[key] = kept[key] unless kept[key].nil?
    end
    normalized
  end

  def normalize_control_step
    clear_sessionless_fields
    self.budget_cents = nil
    self.input_asset_specs = []
  end

  def normalize_action_step
    clear_sessionless_fields
    self.input_asset_specs = []
    self.agent_id = nil
    self.required_agent_runtime = nil
    self.preferred_model = nil
    self.reasoning_effort = nil
    self.on_failure = "fail" if on_failure == "retry"
    self.skip_policy = "never"
    self.output_asset_specs = [ { "name" => kind_config["output_name"] } ]
  end

  def normalize_run_workflow_step
    clear_sessionless_fields
    self.budget_cents = nil
    self.input_asset_specs = []
    self.agent_id = nil
    self.required_agent_runtime = nil
    self.preferred_model = nil
    self.reasoning_effort = nil
    self.skip_policy = "never"
    self.output_asset_specs = run_workflow_output_specs
  end

  # The files the node hands on (Workflows::CollectedOutput names them): each collected output, under the node's output
  # folder, or for a For each its item list and one list per collected output.
  def run_workflow_output_specs
    collect = kind_config.to_h["collect"]
    return [] if collect && !(collect.is_a?(Array) && collect.size <= RUN_WORKFLOW_COLLECT_MAX)
    return [] unless SafeRelativePath.valid?(kind_config["output_name"])

    Workflows::CollectedOutput.declared_names(kind_config).uniq.map { |name| { "name" => name } }
  end

  def clear_sessionless_fields
    self.allow_non_interactive = true
    self.bmad_enabled = false
    resource_list_columns.each_key { |list| self[list] = [] if public_send(list).present? }
  end

  def normalized_action_config(config)
    normalized = config.slice(*ACTION_CONFIG_KEYS).compact
    normalized["arguments"] = {} unless normalized.key?("arguments")
    normalized["effect"] = "read" if Nodes::Contract::DATA_TARGETS.include?(normalized["target"])
    normalized["output_format"] = "json" if normalized["target"] == "transform" && !normalized.key?("output_format")
    apply_http_request_defaults(normalized) if normalized["target"] == "http_request"
    normalized["output_name"] = default_output_name(normalized) if normalized["output_name"].blank?
    normalized
  end

  def apply_http_request_defaults(config)
    config["method"] = "GET" unless config.key?("method")
    config["timeout_seconds"] = HTTP_REQUEST_DEFAULT_TIMEOUT_SECONDS unless config.key?("timeout_seconds")
    config["max_bytes"] = HTTP_REQUEST_DEFAULT_MAX_BYTES unless config.key?("max_bytes")
    config["secret_header"] = "Authorization" if config["secret_id"] && !config.key?("secret_header")
  end

  def default_output_name(config)
    return "response.json" if config["target"] == "http_request"
    return CONDITION_DEFAULT_OUTPUT_NAME if config["target"] == "condition"
    return ACTION_DEFAULT_OUTPUT_NAME unless config["target"] == "transform"

    config["output_format"] == "text" ? "result.txt" : ACTION_DEFAULT_OUTPUT_NAME
  end

  def kind_config_valid
    case kind.to_s
    when "approval" then validate_approval_config
    when "wait" then validate_wait_config
    when "action" then validate_action_config
    when "run_workflow" then validate_run_workflow_config
    end
  end

  def validate_run_workflow_config
    config = kind_config
    errors.add(:kind_config, "workflow_id must be an integer") if config.key?("workflow_id") && !config["workflow_id"].is_a?(Integer)
    unless !config.key?("budget_cents") || (config["budget_cents"].is_a?(Integer) && (1..Budgets::MAX_CENTS).cover?(config["budget_cents"]))
      errors.add(:kind_config, "budget_cents must be an integer between 1 and #{Budgets::MAX_CENTS}")
    end
    errors.add(:kind_config, "output_name must be a plain relative file name") unless SafeRelativePath.valid?(config["output_name"])
    body = run_workflow_body(config)
    validate_for_each(config, body)
    validate_run_workflow_inputs(config["inputs"], body)
    validate_run_workflow_collect(config["collect"], body)
  end

  def validate_for_each(config, body)
    return unless config.key?("for_each")

    messages = Workflows::ForEach.errors(config["for_each"])
    messages.each { |message| errors.add(:kind_config, message) }
    return unless body && messages.empty?

    Workflows::ForEach.body_errors(Workflows::RunInputs.declared(body), config["inputs"]).each { |message| errors.add(:kind_config, message) }
  end

  def run_workflow_body(config)
    return unless workflow&.scope_type == "Project" && config["workflow_id"].is_a?(Integer)

    Workflow.find_by(id: config["workflow_id"], scope_type: "Project", scope_id: workflow.scope_id)
  end

  def validate_run_workflow_inputs(inputs, body)
    inputs = {} if inputs.nil?
    return errors.add(:kind_config, "inputs must be an object of run input names to bindings") unless inputs.is_a?(Hash)

    port_errors = Modules::PortBindings.errors(inputs)
    port_errors.each { |message| errors.add(:kind_config, message) }
    return unless body && port_errors.empty?

    declared = Workflows::RunInputs.declared(body)
    (inputs.keys - declared.map(&:name)).each { |name| errors.add(:kind_config, "inputs: #{body.name} has no run input named #{name}") }
    declared.each do |input|
      binding = inputs[input.name]
      if binding.nil?
        next if input.name == Workflows::ForEach::ITEM_INPUT && kind_config.key?("for_each")

        errors.add(:kind_config, "inputs: #{body.name} needs a value for the run input #{input.name}") if input.required && input.default.nil?
      elsif binding.key?("literal")
        _, error = Workflows::RunInputs.coerce(input, binding["literal"])
        errors.add(:kind_config, "inputs: #{input.name} #{error}") if error
      end
    end
  end

  def validate_run_workflow_collect(collect, body)
    return if collect.nil?

    unless collect.is_a?(Array) && collect.all? { |entry| collect_entry?(entry) }
      return errors.add(:kind_config, "collect must be a list of {step_key, output_name}")
    end
    errors.add(:kind_config, "collect can name at most #{RUN_WORKFLOW_COLLECT_MAX} outputs") if collect.size > RUN_WORKFLOW_COLLECT_MAX
    names = collect.map { |entry| entry["output_name"] }
    names.tally.each { |name, count| errors.add(:kind_config, "collect names #{name} twice") if count > 1 }
    errors.add(:kind_config, "collect can't name an output items: its list would be called #{Workflows::CollectedOutput::ITEMS_FILE}") if kind_config.key?("for_each") && names.include?(Workflows::CollectedOutput::ITEMS_NAME)
    return unless body

    steps = body.steps.not_deleted.index_by { |step| step.id.to_s }
    collect.each do |entry|
      step = steps[entry["step_key"]]
      if step.nil?
        errors.add(:kind_config, "collect: #{body.name} has no step #{entry['step_key']}")
      elsif step.output_specs.map(&:name).exclude?(entry["output_name"])
        errors.add(:kind_config, "collect: #{body.name} has no output #{entry['output_name']} on that step")
      end
    end
  end

  def collect_entry?(entry)
    entry.is_a?(Hash) && entry.keys.sort == %w[output_name step_key] && entry.values.all? { |value| value.is_a?(String) && value.present? } &&
      SafeRelativePath.valid?(entry["output_name"])
  end

  def validate_action_config
    config = kind_config
    case config["target"]
    when "mcp_tool"
      errors.add(:kind_config, "mcp_server_id must be an integer") unless config["mcp_server_id"].is_a?(Integer)
      errors.add(:kind_config, "tool must be a tool name") unless config["tool"].is_a?(String) && config["tool"].present?
    when "wrapper"
      errors.add(:kind_config, "tool_id must be an integer") unless config["tool_id"].is_a?(Integer)
    when "rest_operation"
      errors.add(:kind_config, "api_operation_id must be an integer") unless config["api_operation_id"].is_a?(Integer)
    when "transform"
      validate_transform_config(config)
    when "condition"
      validate_condition_config(config)
    when "http_request"
      Egress::RequestCheck.shape_errors(config).each { |message| errors.add(:kind_config, message) }
    else
      errors.add(:kind_config, "target must be one of: #{ACTION_TARGETS.join(', ')}")
    end
    errors.add(:kind_config, "effect must be one of: #{ACTION_EFFECTS.join(', ')}") unless ACTION_EFFECTS.include?(config["effect"])
    errors.add(:kind_config, "expression is only for a transform") if !%w[transform condition].include?(config["target"]) && config.key?("expression")
    errors.add(:kind_config, "output_format is only for a transform") if config["target"] != "transform" && config.key?("output_format")
    if config["target"] != "http_request"
      HTTP_REQUEST_KEYS.each { |key| errors.add(:kind_config, "#{key} is only for a Read a URL step") if config.key?(key) }
    end
    errors.add(:kind_config, "output_name must be a plain relative file name") unless SafeRelativePath.valid?(config["output_name"])
    validate_action_block_reference(config["block"]) if config.key?("block")
    arguments = config["arguments"]
    if !arguments.is_a?(Hash)
      errors.add(:kind_config, "arguments must be an object")
    elsif arguments.to_json.bytesize > ACTION_ARGUMENTS_MAX_BYTES
      errors.add(:kind_config, "arguments must be at most #{ACTION_ARGUMENTS_MAX_BYTES / 1024} KB")
    elsif Actions::OutputInputs.references(arguments).size > ACTION_OUTPUT_REFERENCES_MAX
      errors.add(:kind_config, "arguments can read at most #{ACTION_OUTPUT_REFERENCES_MAX} step outputs")
    else
      validate_action_file_links(config["target"], arguments)
    end
  end

  def validate_transform_config(config)
    if config["expression"].to_s.strip.empty?
      errors.add(:kind_config, "expression is required")
    else
      Transforms::Expression.errors(config["expression"]).each { |message| errors.add(:kind_config, message) }
    end
    format = config["output_format"]
    if !TRANSFORM_FORMATS.include?(format)
      errors.add(:kind_config, "output_format must be one of: #{TRANSFORM_FORMATS.join(', ')}")
    elsif format == "json" && !config["output_name"].to_s.end_with?(".json")
      errors.add(:kind_config, "output_name must end in .json for a json result")
    elsif format == "text" && !config["output_name"].to_s.end_with?(".txt", ".md")
      errors.add(:kind_config, "output_name must end in .txt or .md for a text result")
    end
    validate_transform_inputs(config["arguments"], "a transform")
  end

  def validate_transform_inputs(arguments, subject)
    names = arguments.is_a?(Hash) ? arguments.keys.map(&:to_s) : []
    errors.add(:kind_config, "#{subject} takes at most #{TRANSFORM_INPUTS_MAX} inputs") if names.size > TRANSFORM_INPUTS_MAX
    errors.add(:kind_config, "input names must be lowercase words like rows or region") unless names.all? { |name| TRANSFORM_INPUT_NAME.match?(name) }
  end

  def validate_condition_config(config)
    expression = config["expression"].to_s
    if expression.strip.empty?
      errors.add(:kind_config, "expression is required")
    elsif expression.bytesize > CONDITION_EXPRESSION_MAX_BYTES
      errors.add(:kind_config, "expression must be at most #{CONDITION_EXPRESSION_MAX_BYTES} bytes")
    else
      Transforms::Expression.errors(expression).each { |message| errors.add(:kind_config, message) }
    end
    errors.add(:kind_config, "output_name must end in .json for a condition") unless config["output_name"].to_s.end_with?(".json")
    validate_transform_inputs(config["arguments"], "a condition")
  end

  def validate_action_file_links(target, arguments)
    messages = Actions::FileLinks.errors(arguments)
    messages << "a Wrapper action can't take a file link" if target == "wrapper" && Actions::FileLinks.references(arguments).any?
    messages.each { |message| errors.add(:kind_config, message) }
  end

  def validate_action_block_reference(block)
    return if block.is_a?(String) && block.length <= ACTION_BLOCK_MAX_LENGTH && Modules::Manifest::REF.match?(block)

    errors.add(:kind_config, "block must be a module block reference like namespace/slug@1")
  end

  def action_steps_enabled
    return if Feature.enabled?(:workflow_action_steps, company: Company.find_by(id: workflow&.company_id))

    errors.add(:kind, "Action steps are not enabled for this company.")
  end

  def logic_nodes_enabled
    return if Feature.enabled?(:workflow_control_nodes, company: Company.find_by(id: workflow&.company_id))

    errors.add(:kind, "Logic nodes are not enabled for this company.")
  end

  def run_workflow_enabled
    company = Company.find_by(id: workflow&.company_id)
    errors.add(:kind, "Action steps are not enabled for this company.") unless Feature.enabled?(:workflow_action_steps, company: company)
    errors.add(:kind, "Logic nodes are not enabled for this company.") unless Feature.enabled?(:workflow_control_nodes, company: company)
  end

  def run_workflow_changed?
    kind_run_workflow? && (new_record? || will_save_change_to_kind? || will_save_change_to_kind_config?)
  end

  def condition_target_changed?
    action_target_changed? && kind_config.to_h["target"] == "condition"
  end

  def action_target_changed?
    action? && (new_record? || will_save_change_to_kind? || will_save_change_to_kind_config? || will_save_change_to_port_bindings?)
  end

  # Structural errors already say what is wrong, and a company without the flag
  # is refused by action_steps_enabled.
  def action_target_valid
    return if errors[:kind_config].any? || workflow.nil?
    return unless Feature.enabled?(:workflow_action_steps, company: Company.find_by(id: workflow.company_id))

    checked = kind_config_with_literals
    messages = if workflow.scope_type == "Project"
                 Actions::TargetCheck.errors(workflow.scope, checked)
    else
                 [ "The action's tool is not available in this project." ]
    end
    if messages.empty? && workflow.scope_type == "Project" && checked["target"] == "http_request"
      messages += Egress::RequestCheck.errors(workflow.scope, checked, check_host: host_added?(checked))
    end
    messages += Actions::BlockCheck.errors(workflow.scope, checked) if messages.empty? && kind_config["block"].present?
    messages.each { |message| errors.add(:base, message) }
  end

  def previous_kind_configs
    [ kind_config_in_database, inherited_kind_config ].select { |config| config.is_a?(Hash) }
  end

  def host_added?(config)
    host = Egress::RequestCheck.declared_host(config.dig("arguments", "url"))
    previous_kind_configs.none? do |before|
      before["secret_id"] == config["secret_id"] && Egress::RequestCheck.declared_host(before.dig("arguments", "url")) == host
    end
  end

  def kind_config_with_literals
    return kind_config unless port_bindings.is_a?(Hash) && kind_config["arguments"].is_a?(Hash)

    kind_config.merge("arguments" => Actions::OutputInputs.map_strings(kind_config["arguments"]) do |text|
      Modules::PortBindings.materialize_literals(text, port_bindings)
    end)
  end

  def validate_approval_config
    timeout = kind_config["timeout_seconds"]
    unless timeout.is_a?(Integer) && APPROVAL_TIMEOUT_SECONDS.cover?(timeout)
      errors.add(:kind_config, "timeout_seconds must be an integer between #{APPROVAL_TIMEOUT_SECONDS.min} and #{APPROVAL_TIMEOUT_SECONDS.max}")
    end
    unless APPROVAL_ON_TIMEOUT.include?(kind_config["on_timeout"])
      errors.add(:kind_config, "on_timeout must be one of: #{APPROVAL_ON_TIMEOUT.join(', ')}")
    end
    errors.add(:kind_config, "allow_edit must be true or false") unless [ true, false ].include?(kind_config["allow_edit"])
    validate_approval_max_revisions
    validate_approval_reviewers
    errors.add(:kind_config, "notify must be true or false") if kind_config.key?("notify") && kind_config["notify"] != false
  end

  def validate_approval_reviewers
    return unless kind_config.key?("reviewers")

    reviewers = kind_config["reviewers"]
    unless reviewers.is_a?(Array) && reviewers.all? { |entry| approval_reviewer_entry?(entry) }
      return errors.add(:kind_config, "reviewers must be a list of {type: user|team, id}")
    end
    return errors.add(:kind_config, "reviewers can name at most #{APPROVAL_REVIEWERS_MAX} people or teams") if reviewers.size > APPROVAL_REVIEWERS_MAX

    validate_added_reviewers(reviewers)
  end

  def approval_reviewer_entry?(entry)
    entry.is_a?(Hash) && entry.keys.sort == %w[id type] && APPROVAL_REVIEWER_TYPES.include?(entry["type"]) && entry["id"].is_a?(Integer)
  end

  # Only what this save adds is checked, so restoring an old version that names someone
  # who has since left still saves.
  def validate_added_reviewers(reviewers)
    project = workflow&.scope
    return unless project.is_a?(Project)

    before = previous_kind_configs.flat_map { |config| Array(config["reviewers"]) }
    added = reviewers - before
    allowed_users = WorkflowTriggers::RunAs.eligible_users(project).where(id: added.select { |e| e["type"] == "user" }.map { |e| e["id"] }).pluck(:id)
    allowed_teams = project.project_teams.where(id: added.select { |e| e["type"] == "team" }.map { |e| e["id"] }).pluck(:id)
    refused = added.reject { |e| (e["type"] == "user" ? allowed_users : allowed_teams).include?(e["id"]) }
    return if refused.empty?

    errors.add(:kind_config, "reviewers include people or teams who can't decide in this project: #{refused.map { |e| e['id'] }.join(', ')}")
  end

  def validate_approval_max_revisions
    revisions = kind_config["max_revisions"]
    return if revisions.is_a?(Integer) && APPROVAL_MAX_REVISIONS.cover?(revisions)

    errors.add(:kind_config, "max_revisions must be an integer between #{APPROVAL_MAX_REVISIONS.min} and #{APPROVAL_MAX_REVISIONS.max}")
  end

  def validate_wait_config
    delay = kind_config["delay_seconds"]
    key = kind_config["until_context_key"]
    if delay.nil? == key.nil?
      errors.add(:kind_config, "needs exactly one of delay_seconds and until_context_key")
    elsif !delay.nil? && !(delay.is_a?(Integer) && WAIT_DELAY_SECONDS.cover?(delay))
      errors.add(:kind_config, "delay_seconds must be an integer between #{WAIT_DELAY_SECONDS.min} and #{WAIT_DELAY_SECONDS.max}")
    elsif !key.nil? && !(key.is_a?(String) && key.match?(CONTEXT_KEY_FORMAT))
      errors.add(:kind_config, "until_context_key must be dotted snake case")
    end
  end

  def control_step_fields
    errors.add(:agent_id, "cannot be set on a #{kind} step") if agent_id.present?
    errors.add(:required_agent_runtime, "cannot be set on a #{kind} step") if required_agent_runtime.present?
    errors.add(:preferred_model, "cannot be set on a #{kind} step") if preferred_model.present?
    errors.add(:output_asset_specs, "cannot be set on a #{kind} step") if output_asset_specs.present?
    errors.add(:on_failure, "cannot be retry on a #{kind} step") if on_failure == "retry"
    errors.add(:skip_policy, "must be never on a #{kind} step") unless skip_policy == "never"
  end

  # WorkflowExecutionWorkflow retries only while max_retries is positive, so a
  # step set to retry with 0 would just fail. Raised rather than refused: old
  # version snapshots and templates hold that pair and must still restore.
  def retry_at_least_once
    self.max_retries = 1 if on_failure == "retry" && max_retries == 0
  end

  REFERENCE_OWNERS = {
    "asset" => :assets, "mcp" => :mcp_servers, "tool" => :tools, "skill" => :skills, "config_item" => :config_items
  }.freeze

  # A reference token binds a resource the same way the id columns do, so it is
  # held to the same ownership rule — only for ids the change adds, as with the
  # columns.
  def instruction_references_belong_to_project
    return unless workflow&.scope_type == "Project" && will_save_change_to_instructions?

    REFERENCE_OWNERS.each do |type, kind|
      added = InstructionReferences.ids(instructions, type) - InstructionReferences.ids(instructions_in_database, type)
      foreign = ProjectOwnedReferences.foreign_ids(workflow.scope, kind, added)
      next if foreign.empty?

      errors.add(:instructions, "reference #{kind.to_s.tr('_', ' ')} outside this project: #{foreign.sort.join(', ')}")
    end
  end

  def canvas_position_valid
    return if canvas_position.nil?

    ok = canvas_position.is_a?(Hash) && canvas_position.keys.sort == %w[x y] &&
         canvas_position.values.all? { |v| v.is_a?(Numeric) && v.to_f.finite? && v.abs <= CANVAS_POSITION_LIMIT }
    errors.add(:canvas_position, "must be {x, y} numbers") unless ok
  end

  def round_canvas_position
    pos = canvas_position
    return unless pos.is_a?(Hash)

    pos = pos.stringify_keys
    return unless pos.keys.sort == %w[x y] && pos.values.all? { |v| v.is_a?(Numeric) && v.to_f.finite? }

    self.canvas_position = pos.transform_values(&:round)
  end

  def composite_valid
    return if composite.nil?

    value = composite
    ok = value.is_a?(Hash) && value.keys.map(&:to_s).sort == COMPOSITE_KEYS.sort &&
         value.values.all?(String) && composite_ref_valid?(value.stringify_keys)
    errors.add(:composite, "must be {ref, instance, node} (a block reference, a UUID and a node name)") unless ok
  end

  def composite_ref_valid?(value)
    ref = value["ref"]
    version = Modules::Manifest.split_ref(ref)&.last
    ref.length <= ACTION_BLOCK_MAX_LENGTH && !version.nil? && version <= Modules::Manifest::MAX_VERSION &&
      value["instance"].match?(COMPOSITE_INSTANCE) && value["node"].match?(COMPOSITE_NODE)
  end

  def port_bindings_valid
    Modules::PortBindings.errors(port_bindings).each { |message| errors.add(:port_bindings, message) }
  end

  # A step id may name a step of this workflow only. A draft key (`new-<n>`) is rewritten by the save that carries it.
  def port_binding_steps_belong_to_workflow
    return unless workflow && port_bindings.is_a?(Hash) && will_save_change_to_port_bindings?

    ids = Modules::PortBindings.output_step_refs(port_bindings).grep(Integer).uniq
    foreign = ids - workflow.steps.not_deleted.where(id: ids).pluck(:id)
    errors.add(:port_bindings, "read steps that are not in this workflow: #{foreign.sort.join(', ')}") if foreign.any?
  end

  # The ports a saved map bound and this save no longer carries, because the step leaves the block instance the map
  # belonged to (its composite is cleared or names another instance, or its map is cleared while it keeps the block: a
  # stored instance never becomes a legacy one that still holds tokens). A stored instance keeps `{{port:x}}` tokens in its
  # text, so without this the next run would read the port's name. A port the same instance still lists is not
  # touched, and one it has no entry for stays an unbound token.
  def materialize_left_ports
    @left_ports = nil
    old = port_bindings_in_database
    was = composite_in_database.to_h.stringify_keys["instance"]
    return unless persisted? && old.is_a?(Hash) && was.present?

    return if composite.to_h.stringify_keys["instance"] == was && !port_bindings.nil?

    self.port_bindings = nil if composite.nil?
    @left_ports = old.except(*port_bindings.to_h.keys)
    carry_left_ports
  rescue Modules::PortBindings::Unmaterializable => e
    errors.add(:port_bindings, e.message)
  end

  def carry_left_ports
    return if @left_ports.empty?

    self.instructions = Modules::PortBindings.materialize_dropped(instructions, @left_ports, whole: false, agent: true)
    sub_steps.each do |sub|
      next if @sub_steps_from_caller || sub.deleted_at || sub.marked_for_destruction?

      sub.instructions = Modules::PortBindings.materialize_dropped(sub.instructions, @left_ports, whole: false, agent: true)
    end
    return unless kind_config.is_a?(Hash) && kind_config["arguments"].is_a?(Hash)

    self.kind_config = kind_config.merge("arguments" => Actions::OutputInputs.map_strings(kind_config["arguments"]) do |text|
      Modules::PortBindings.materialize_dropped(text, @left_ports, whole: text.match?(Modules::Composite::WHOLE_PORT), agent: false)
    end)
  end

  def normalize_port_binding_steps
    return unless port_bindings.is_a?(Hash)

    self.port_bindings = Modules::PortBindings.remap(port_bindings) { |ref| Modules::PortBindings.normalize_step(ref) }
  end

  def normalize_branch_dependencies
    @branch_key_collision = false
    self.branch_dependencies = nil if branch_dependencies == {}
    return unless branch_dependencies.is_a?(Hash)

    pairs = branch_dependencies.map { |key, value| [ canonical_branch_key(key), value.is_a?(Symbol) ? value.to_s : value ] }
    @branch_key_collision = pairs.map(&:first).uniq.size < pairs.size
    self.branch_dependencies = pairs.to_h unless @branch_key_collision
  end

  def canonical_branch_key(key)
    key.to_s.match?(/\A\d+\z/) ? key.to_i.to_s : key.to_s
  end

  def branch_dependencies_enabled
    return if Feature.enabled?(:workflow_control_nodes, company: Company.find_by(id: workflow&.company_id))

    errors.add(:base, "Logic nodes are not enabled for this company.")
  end

  def branch_dependencies_valid
    return if branch_dependencies.nil?

    unless branch_dependencies.is_a?(Hash)
      errors.add(:base, :branch_dependencies_not_a_hash, message: "Branch edges must be an object of step id to then or else.")
      return
    end
    if branch_dependencies.size > BRANCH_DEPENDENCIES_MAX
      errors.add(:base, :branch_dependencies_too_many, message: "A step takes at most #{BRANCH_DEPENDENCIES_MAX} branch edges.")
      return
    end

    if @branch_key_collision
      errors.add(:base, :branch_edge_duplicate, message: "A step has one branch edge from each Condition.")
      return
    end

    names = workflow ? workflow.steps.not_deleted.where.not(id: id).pluck(:id, :name).to_h : {}
    branch_dependencies.each do |key, branch|
      unless key.to_s.match?(/\A\d+\z/) && Array(depends_on_step_ids).include?(key.to_i)
        errors.add(:base, :branch_edge_without_dependency,
                   message: "A branch edge needs the step to run after #{names[key.to_i] || key}.")
      end
      errors.add(:base, :branch_value_invalid, message: "A branch is then or else.") unless BRANCHES.include?(branch)
    end
  end

  def depends_on_step_ids_valid
    return if depends_on_step_ids.blank?

    if depends_on_step_ids.include?(id)
      errors.add(:depends_on_step_ids, "cannot include self")
      return
    end

    siblings = workflow.steps.not_deleted.where.not(id: id).pluck(:id, :name, :depends_on_step_ids)
    invalid_ids = depends_on_step_ids - siblings.map(&:first)
    if invalid_ids.any?
      errors.add(:depends_on_step_ids, "contains invalid step ids: #{invalid_ids.join(', ')}")
      return
    end

    cycle = dependency_cycle(siblings)
    errors.add(:depends_on_step_ids, "would create a cycle: #{cycle.join(' → ')}") if cycle
  end

  # A run starts only the steps whose dependencies have all finished, so steps
  # that wait on each other never start, and the run ends with them still pending.
  def dependency_cycle(siblings)
    return nil if new_record?

    names = siblings.to_h { |step_id, step_name, _| [ step_id, step_name ] }.merge(id => name)
    graph = siblings.to_h { |step_id, _, deps| [ step_id, Array(deps) ] }.merge(id => depends_on_step_ids)
    path = path_back_to_self(graph)
    path&.map { |step_id| names[step_id] }
  end

  def path_back_to_self(graph)
    stack = [ [ id, [ id ] ] ]
    seen = Set.new
    until stack.empty?
      step_id, path = stack.pop
      graph.fetch(step_id, []).each do |dep|
        return path + [ id ] if dep == id
        next unless seen.add?(dep)

        stack.push([ dep, path + [ dep ] ])
      end
    end
    nil
  end
end
