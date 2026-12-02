# frozen_string_literal: true

module Activities
  module Workflow
    class PrepareStepActivity < ::Activities::Base
      NO_SESSION = SessionService::NO_SESSION_MESSAGE

      def execute(input)
        step_run = StepRun.find(input["step_run_id"])

        return fail_step(step_run, nil, [ NO_SESSION ], message: NO_SESSION) unless step_run.step.runs_session?

        stopped = ::Workflows::RunGuard.refuse(step_run)
        if stopped
          return { "step_run_id" => step_run.id, "step_id" => step_run.step_id, "workflow_run_id" => step_run.workflow_run_id,
                   "failed" => true, "validation_errors" => [ stopped ] }
        end

        branch_reason = ::Workflows::BranchGuard.reason(step_run)
        return fail_step(step_run, nil, [ branch_reason ], message: branch_reason, error_category: :branch_not_taken) if branch_reason

        verdict = Budgets::Ledger.new(step_run).verdict(starting: true)
        return refuse_for_budget(step_run, verdict) if verdict

        references = check_references(step_run)
        return fail_step(step_run, "Reference check failed", references) if references.any?

        contexts = check_context(step_run)
        return fail_step(step_run, "Context check failed", contexts) if contexts.any?

        validation = validate_inputs(step_run)
        return fail_step(step_run, "Input validation failed", validation.errors) unless validation.valid?

        # The copy of the issue's files races the run's start; the session, its
        # workspace and its context about those files are all made after this.
        ::Trackers::IssueFileCopy.new(step_run.workflow_run).await
        step_run.mark_running!
        step_run.create_sub_step_runs!

        {
          "step_run_id" => step_run.id,
          "step_id" => step_run.step_id,
          "workflow_run_id" => step_run.workflow_run_id
        }
      end

      private

      # Before anything is built, so a refused start costs nothing. A retry reaches here as a
      # new step run and is refused on the spend of its earlier attempts, which is what
      # bounds retries without the workflow having to know about budgets.
      def refuse_for_budget(step_run, verdict)
        message = verdict.message(:refused_start)
        verdict.mark_failed(step_run.workflow_run)
        fail_step(step_run, nil, [ message ], message: message, error_category: :budget_exceeded)
      end

      def fail_step(step_run, label, errors, message: "#{label}: #{errors.join(', ')}", error_category: nil)
        step_run.mark_failed!(message, error_category: error_category)
        {
          "step_run_id" => step_run.id,
          "step_id" => step_run.step_id,
          "workflow_run_id" => step_run.workflow_run_id,
          "failed" => true,
          "validation_errors" => errors
        }
      end

      # A reference the agent would read as "[missing reference]" fails the step
      # here, before a session is spent on it.
      def check_references(step_run)
        return [] if InstructionReferences.scan(step_run.step.instructions).empty? && !step_run.step.port_bindings.is_a?(Hash)

        workflow_run = step_run.workflow_run
        DataFlow::Check.for_workflow(step_run.step.workflow, project: workflow_run.project,
                                                             run_input_asset_ids: workflow_run.input_asset_ids)
                       .errors
                       .select { |issue| issue.step_key == step_run.step_id.to_s && issue.code.in?(DataFlow::Check::REFERENCE_CODES) }
                       .map(&:message)
      rescue StandardError => e
        Rails.logger.error("[PrepareStepActivity] Reference check crashed: #{e.class}: #{e.message}")
        [ "reference check could not run: #{e.message}" ]
      end

      # An agent reads a context binding as text, so a key the run lacks is refused here rather than rendered as a
      # placeholder. An action step's arguments report the same gap from the pipeline.
      def check_context(step_run)
        map = step_run.step.port_bindings
        return [] unless map.is_a?(Hash)

        texts = [ step_run.step.instructions, *step_run.step.sub_steps.active.pluck(:instructions) ].compact
        used = texts.flat_map { |text| text.scan(Modules::Composite::PORT_TOKEN).flatten }.uniq
        context = step_run.workflow_run.shared_context.to_h
        used.flat_map do |name|
          binding = map[name]
          next [] if binding.nil?
          next [ "port #{name} has an invalid binding" ] unless binding.is_a?(Hash)

          key = binding["context"]
          key && !context_has?(context, key) ? [ "the run's context has no value for #{key}" ] : []
        end.uniq
      end

      def context_has?(context, key)
        key.to_s.split(".").reduce(context) do |node, part|
          return false unless node.is_a?(Hash) && node.key?(part)

          node[part]
        end
        true
      end

      # A validator that crashed has not judged the step's inputs, so the step does
      # not start on them — the same rule CompleteStepActivity#validate_outputs keeps.
      def validate_inputs(step_run)
        step = step_run.step
        workflow_run = step_run.workflow_run

        available = collect_available_input_names(step, workflow_run)
        InputValidator.new(step, available).validate!
      rescue StandardError => e
        Rails.logger.error("[PrepareStepActivity] Input validation crashed: #{e.class}: #{e.message}")
        InputValidator::Result.new(valid?: false, errors: [ "input validation could not run: #{e.message}" ])
      end

      # Outputs of every step this one runs after, directly or not — what
      # WorkflowStepStrategy#inject_prior_step_outputs copies in — and the active
      # assets SessionConfigResolver#resolve_input_asset_ids mounts, by name and by
      # their folder path.
      def collect_available_input_names(step, workflow_run)
        names = []

        upstream_ids = step.upstream_step_ids
        if upstream_ids.present?
          names += workflow_run.workflow_run_assets
            .joins("JOIN step_runs ON step_runs.id = workflow_run_assets.produced_by_step_run_id")
            .where(step_runs: { step_id: upstream_ids })
            .pluck(:name)
        end

        injected_asset_ids = (step.workflow&.base_asset_ids || []) +
                             (step.asset_ids || []) +
                             (workflow_run.input_asset_ids || [])
        if injected_asset_ids.present?
          names += ::Asset.accessible_from_project(workflow_run.project).where(id: injected_asset_ids.uniq)
                          .flat_map { |asset| [ asset.name, asset.picker_name ] }
        end

        names.uniq
      end
    end
  end
end
