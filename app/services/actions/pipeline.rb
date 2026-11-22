# frozen_string_literal: true

module Actions
  # Every action step runs through this one template, whatever its transport: the checks, the attempt mark, the
  # ActionCall, the outcome, the output and the redaction all happen here. A transport only makes the call and returns
  # a Connectors::Result, so it cannot skip a check or record anything itself.
  class Pipeline
    ERROR_LIMIT = 500
    REDACTED = "[redacted]"
    NEEDS_OUTPUTS = :needs_outputs
    RUN_BUDGET_LOCK = 7_301
    WRAPPER_OUTPUTS = "A Wrapper action can't read step outputs: its parameters become part of a shell command."

    Refusal = Data.define(:category, :message)
    Attempt = Data.define(:transport, :connection, :operation, :arguments, :action_call, :tool_result, :estimate)

    def self.start(step_run:, kind_config:, depends_on_step_ids:)
      new(step_run, kind_config).start(depends_on_step_ids)
    end

    def self.status(handle:, step_run: nil) = new(step_run, {}).status(handle)

    def self.finish(step_run:, handle:, stopped:, kind_config:)
      new(step_run, kind_config).finish(handle, stopped)
    end

    def initialize(step_run, kind_config)
      @step_run = step_run
      @config = kind_config.to_h
    end

    def start(depends_on)
      outputs = read_outputs if outputs_needed?
      @block_cost_cents = block_cost_cents if capped?
      attempt = @step_run.with_lock { begin_attempt(depends_on, outputs) }
      if attempt == NEEDS_OUTPUTS
        outputs = read_outputs
        attempt = @step_run.with_lock { begin_attempt(depends_on, outputs) }
      end
      workflow_run.mark_budget_failed! if @run_budget_refused
      return attempt if attempt.is_a?(Hash)

      attempt.transport.async? ? call_async(attempt) : call_sync(attempt)
    end

    def status(handle) = { "state" => ToolResult.find(handle["tool_result_id"]).state }

    def finish(handle, stopped)
      tool_result = attempt_record(handle["tool_result_id"])
      action_call = last_call
      return close_stopped(tool_result, action_call, stopped) if stopped || outcome.terminal?(@step_run)

      { "outcome" => finish_async(tool_result, action_call)["outcome"] }
    end

    private

    def outcome = StepRunOutcome

    def effect = @config["effect"]

    def workflow_run = @step_run.workflow_run

    def project = workflow_run.project

    def last_call = ActionCall.where(step_run: @step_run).order(:id).last

    def transport_for(target)
      Connectors::Registry.for_target(target).new
    rescue Connectors::Registry::Unknown
      nil
    end

    def transport_of(action_call) = Connectors::Registry.for_target(action_call&.target_type).new

    def output_references = @output_references ||= OutputInputs.references(@config["arguments"])

    def wrapper_outputs? = output_references.any? && @config["target"] == "wrapper"

    def reads_outputs? = output_references.any? && @config["target"] != "wrapper"

    # Storage is read before the row lock is taken, and only for a step run that is still to be attempted: a second
    # start of one already attempted must end as outcome unknown whatever the outputs are. The check in the lock stays
    # the authority, and asks for a second round when it finds work the peek didn't expect.
    def outputs_needed?
      return false unless reads_outputs?

      state, attempted_at = StepRun.where(id: @step_run.id).pick(:state, :action_attempted_at)
      !StepRunOutcome::TERMINAL_STATES.include?(state.to_s) && (attempted_at.nil? || effect == "read")
    end

    def read_outputs
      OutputInputs.load(workflow_run: workflow_run, refs: output_references.first(Step::ACTION_OUTPUT_REFERENCES_MAX))
    end

    def begin_attempt(depends_on, outputs)
      return outcome.done(@step_run) if outcome.terminal?(@step_run)
      return already_attempted if @step_run.action_attempted_at && effect != "read"
      return NEEDS_OUTPUTS if outputs.nil? && reads_outputs?
      return outcome.fail!(@step_run, :action_invalid_arguments, WRAPPER_OUTPUTS) if wrapper_outputs?

      checked = check(depends_on, outputs)
      return outcome.fail!(@step_run, checked.category, checked.message) if checked.is_a?(Refusal)

      now = Time.current
      @step_run.update!(action_attempted_at: now)
      @step_run.mark_running! unless @step_run.running?
      action_call = ActionCall.create!(step_run: @step_run, **call_attributes(checked.transport, checked.operation),
                                       arguments: checked.arguments, attempted_at: now,
                                       estimated_cost_cents: checked.estimate)
      checked.tool_result&.save!
      checked.with(action_call: action_call)
    end

    def already_attempted
      label = transport_for(@config["target"])&.config_label(@config, project) || "the action's tool"
      message = "This action may already have run, so it was not sent again. Check #{label} before retrying."
      action_call = last_call || ActionCall.create!(step_run: @step_run, **call_attributes(transport_for(@config["target"])),
                                                    attempted_at: @step_run.action_attempted_at)
      action_call.finish!(outcome: "unknown", error: message) if action_call.outcome.nil?
      outcome.fail!(@step_run, :action_outcome_unknown, message)
    end

    def call_attributes(transport, operation = nil)
      { target_type: @config["target"], mcp_server_id: @config["mcp_server_id"],
        tool_name: transport&.recorded_name(@config, operation), tool_id: @config["tool_id"],
        api_operation_id: @config["api_operation_id"], effect: effect }
    end

    def new_tool_result(connection)
      ToolResult.new(tool: connection, step_run: @step_run, execution_id: ToolResult.generate_id, state: "processing")
    end

    def check(depends_on, outputs)
      revoked = project && Packages::RevocationCheck.new(project).refusal(@config)
      return Refusal.new(:action_target_missing, revoked) if revoked

      resolved = project && Catalog.new(project).resolve(@config)
      unless resolved && resolved.transport.scope_of(resolved.connection) == project
        return Refusal.new(:action_target_missing, "The action's tool is not available in this project.")
      end

      transport, connection, operation = resolved.transport, resolved.connection, resolved.operation
      return drifted(transport, connection, operation) if operation.drifted

      unless Effect.at_least?(effect, operation.base_effect)
        return Refusal.new(:action_failed, "The #{transport.operation_noun}'s own effect is now #{operation.base_effect}, " \
                                           "stricter than this step's #{effect}. Update the step before running it.")
      end
      if Effect.needs_approval?(effect) && !approved_in_run?(depends_on)
        return Refusal.new(:action_not_approved, "This action needs an approval that was given in this run.")
      end

      estimate = estimated_cost_cents(operation)
      lock_run_budget
      exceeded = Budgets::Ledger.new(@step_run).verdict(estimate_cents: estimate, starting: true)
      if exceeded
        @run_budget_refused = exceeded.scope == :run
        return Refusal.new(:budget_exceeded, exceeded.message(:refused_action))
      end

      arguments = resolved_arguments(transport, operation, outputs)
      return arguments if arguments.is_a?(Refusal)

      Attempt.new(transport: transport, connection: connection, operation: operation, arguments: arguments,
                  action_call: nil, tool_result: transport.async? ? new_tool_result(connection) : nil, estimate: estimate)
    rescue NotImplementedError, ActiveRecord::AssociationTypeMismatch => e
      Refusal.new(:action_failed, "#{e.class.name} while preparing #{preparing_label(resolved)}")
    end

    def capped? = @step_run.budget_cents.present? || workflow_run.budget_cents.present?

    # A block's cost can only raise what the operation declares, as its effect can. It is read only when a cap
    # exists, before the step run's row lock is taken.
    def estimated_cost_cents(operation)
      [ operation.cost_cents, @block_cost_cents ].compact.max
    end

    def block_cost_cents
      return unless @config["block"].present?

      Modules::Registry.new(project).block_cost_cents(@config["block"].to_s)
    end

    # Parallel action steps of one run lock different step runs, so without this each would read the same
    # committed spend and all pass. The transaction-scoped lock is held until the attempt (and its estimate)
    # is committed, which makes the check and the record atomic per run. Runs without a cap take none.
    def lock_run_budget
      return unless workflow_run.budget_cents

      ApplicationRecord.connection.execute(
        ApplicationRecord.sanitize_sql_array([ "SELECT pg_advisory_xact_lock(?, ?)", RUN_BUDGET_LOCK, workflow_run.id % 2_147_483_647 ])
      )
    end

    def preparing_label(resolved)
      resolved ? resolved.transport.label(resolved.connection, resolved.operation) : "the action's tool"
    rescue NotImplementedError
      "the action's tool"
    end

    def drifted(transport, connection, operation)
      Refusal.new(:action_tool_drifted, "#{operation.name} on #{transport.owner(connection)} changed since it was approved. " \
                                        "Review the change on the server page before running this step.")
    end

    def approved_in_run?(depends_on)
      approvals = Step.not_deleted.where(id: depends_on, kind: "approval").select(:id)
      workflow_run.step_runs.where(step_id: approvals, state: "completed").exists?
    end

    def resolved_arguments(transport, operation, outputs)
      return invalid_arguments(too_many_outputs) if output_references.size > Step::ACTION_OUTPUT_REFERENCES_MAX

      arguments = Arguments.resolve(@config["arguments"] || {}, shared_context: workflow_run.shared_context,
                                                                  outputs: outputs.to_h)
      blocker = transport.action_blocker(operation.input_schema, arguments)
      return invalid_arguments(blocker) if blocker

      error = schema_error(operation.input_schema, arguments)
      error ? invalid_arguments("Arguments don't match the tool: #{error}") : arguments
    rescue Arguments::Missing => e
      invalid_arguments("The run's context has no value for #{e.key}.")
    rescue Arguments::Unavailable => e
      invalid_arguments(unavailable_message(e))
    end

    def too_many_outputs
      "The arguments read more than #{Step::ACTION_OUTPUT_REFERENCES_MAX} step outputs."
    end

    def unavailable_message(error)
      ref = error.ref
      return "An output the arguments name can't be read: #{error.reason}." unless ref.valid?

      step_name = workflow_run.workflow.steps.where(id: ref.id.to_s[/\A\d+\z/]).pick(:name) || "a step"
      "The output #{ref.name} of #{step_name} isn't available: #{error.reason}."
    end

    def schema_error(schema, arguments)
      return nil unless schema.is_a?(Hash) && schema.any?

      first = JSONSchemer.schema(schema).validate(arguments).first
      first && (output_references.empty? ? first["error"] : content_safe_error(first))
    rescue StandardError => e
      "its input schema can't be read (#{e.class.name.demodulize})"
    end

    # json_schemer's message names the JSON pointer, whose deeper keys can come from a file: keep the top-level argument.
    def content_safe_error(error)
      argument = error["data_pointer"].to_s.split("/").reject(&:empty?).first
      argument ? "the value of #{argument} does not fit its schema" : "the arguments do not fit its schema"
    end

    def invalid_arguments(message) = Refusal.new(:action_invalid_arguments, message)

    def context(attempt)
      Connectors::Context.new(project: project, user: workflow_run.user, step_run_id: @step_run.id,
                              run_id: workflow_run.id, tool_result_id: attempt.tool_result&.id)
    end

    def make_call(attempt)
      attempt.transport.call(connection: attempt.connection, operation: attempt.operation, arguments: attempt.arguments,
                             context: context(attempt))
    end

    def label(attempt) = attempt.transport.label(attempt.connection, attempt.operation)

    # Only the transport's own, already-redacted strings are kept: an exception escaping it (a Faraday error, the MCP
    # gem's) may carry the request headers.
    def call_sync(attempt)
      label = label(attempt)
      result = scrubbed(make_call(attempt))
      attempt.action_call.update!(config_item_names: Array(result.config_item_names))
      return unknown(attempt, "#{result.error.to_s.chomp('.')}. #{outcome.unknown_advice(label)}") if result.unknown?
      return close(attempt, "failed", :action_failed, result.error.to_s) unless result.ok?

      outcome.complete!(@step_run, attempt.action_call, @config, payload(result), redact: result.redactor) do |call|
        "Called #{label} (#{effect}) in #{call.duration_ms} ms"
      end
    rescue ::MCP::ToolCaller::AuthRequired => e
      close(attempt, "failed", :action_auth_required, e.message)
    rescue ::ConfigItems::ReferenceResolver::Missing => e
      names = Array(attempt.action_call.config_item_names) | attempt.transport.missing_config_item_names(e)
      attempt.action_call.update!(config_item_names: names)
      close(attempt, "failed", :action_failed, "#{attempt.transport.owner(attempt.connection)} needs #{e.message}.")
    rescue StandardError => e
      unknown(attempt, "#{e.class.name} while calling #{label}. #{outcome.unknown_advice(label)}")
    end

    def call_async(attempt)
      result = scrubbed(make_call(attempt))
      return { "mode" => "async" }.merge(result.structured) if result.ok?
      return unknown(attempt, result.error.to_s) if result.unknown?

      attempt.tool_result.update!(state: "failed", error: "The container did not start")
      close(attempt, "failed", :action_failed, result.error.to_s)
    rescue StandardError
      unknown(attempt, "#{label(attempt)} may have started. Check it before retrying.")
    end

    # A transport's own redactor is applied to everything the pipeline stores or audits, so a transport that returns raw
    # fields plus a redactor cannot leak a secret into the output file or ActionCall#error. Idempotent for transports
    # that already redact.
    def scrubbed(result)
      redact = result.redactor
      return result unless redact

      result.dup.tap do |copy|
        copy.error = redact.call(result.error.to_s) unless result.error.nil?
        copy.text = redact.call(result.text.to_s) unless result.text.nil?
        copy.structured = scrub_value(result.structured, redact)
      end
    end

    def scrub_value(value, redact)
      case value
      when String then redact.call(value)
      when Hash then value.to_h { |key, entry| [ key.is_a?(String) ? redact.call(key) : key, scrub_value(entry, redact) ] }
      when Array then value.map { |entry| scrub_value(entry, redact) }
      else value
      end
    end

    def payload(result) = result.structured.nil? ? result.text.to_s : result.structured

    def unknown(attempt, message) = close(attempt, "unknown", :action_outcome_unknown, message)

    def close(attempt, call_outcome, category, message)
      @step_run.with_lock do
        attempt.action_call.finish!(outcome: call_outcome, error: message)
        outcome.fail!(@step_run, category, message)
      end
    end

    def attempt_record(id)
      id ? ToolResult.find_by!(id: id, step_run: @step_run) : ToolResult.where(step_run: @step_run).order(:id).last
    end

    # The step ended while the call ran: its result no longer becomes the step's, but the call is closed so it never
    # reads as still running.
    def close_stopped(tool_result, action_call, stopped)
      @step_run.with_lock do
        state = outcome.terminal?(@step_run) ? @step_run.state.to_s : stopped
        close_stopped_call(action_call, tool_result, state) if action_call && action_call.outcome.nil?
        { "outcome" => state }
      end
    end

    def close_stopped_call(action_call, tool_result, state)
      return action_call.finish!(outcome: "succeeded") if tool_result&.state == "completed"

      label = tool_result ? action_call.target_label : "the Wrapper"
      action_call.finish!(outcome: "unknown",
                          error: "The step ended as #{state} while #{label} ran. #{outcome.unknown_advice(label)}")
    end

    def finish_async(tool_result, action_call)
      return @step_run.with_lock { outcome.fail!(@step_run, :action_failed, "The Wrapper never started.") } unless tool_result && action_call

      label = action_call.target_label
      result = transport_of(action_call).finish({ "tool_result_id" => tool_result.id })
      redact = config_redactor(Array(result.config_item_names))
      return succeed(tool_result, action_call, label, result.structured, redact) if result.ok?

      call_outcome, category, message = failure(result, label, redact)
      @step_run.with_lock do
        action_call.finish!(outcome: call_outcome, error: message) if action_call.outcome.nil?
        outcome.fail!(@step_run, category, message)
      end
    end

    def succeed(tool_result, action_call, label, payload, redact)
      outcome.complete!(@step_run, action_call, @config, payload, redact: redact) do |call|
        "Called #{label} (#{effect}) in #{tool_result.duration_ms || call.duration_ms} ms"
      end
    end

    def failure(result, label, redact)
      return [ "failed", :action_failed, redact.call(result.error.to_s)[0, ERROR_LIMIT] ] unless result.unknown?

      [ "unknown", :action_outcome_unknown,
        "#{label} #{redact.call(result.error.to_s.truncate(ERROR_LIMIT))}. #{outcome.unknown_advice(label)}" ]
    end

    # An asynchronous call's config items reach its process as environment variables, so its own output may print them.
    def config_redactor(names)
      lambda do |text|
        next text if names.empty? || project.nil?

        values = ConfigItem.where(name: names, scope: [ project, project.company ]).filter_map(&:decrypted_value)
        values.select { |value| value.length >= 4 }.sort_by { |value| -value.length }
              .reduce(text) { |scrubbed, value| scrubbed.gsub(value, REDACTED) }
      end
    end
  end
end
