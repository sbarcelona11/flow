# frozen_string_literal: true

module Workflows
  # What a Run a workflow step may name as its body, checked over the whole project's run_workflow references the way
  # Governance and BranchCheck are: Versions runs it on every workflow write, and a run checks it again at start.
  #
  # A body is an active, non-draft workflow of the same project. A workflow may not run itself, directly or through a
  # chain, and a chain is at most two levels deep. A step repeated for each item may not sit in a workflow that another
  # one runs, and may not run a workflow that has a loop in it or below it: loops never nest.
  module RunWorkflowCheck
    BODY = "The workflow to run must be an active workflow of this project, not a draft."
    DEPTH = "A workflow run by another one can run one more workflow, not a third level."
    LOOP = "A workflow repeated for each item can't repeat another workflow itself."
    MAX_DEPTH = 2

    module_function

    def errors(step)
      return [] unless step.kind_run_workflow? && step.workflow

      found = input_step_errors(step)
      body_id = step.kind_config.to_h["workflow_id"]
      return found if body_id.nil?

      workflow = step.workflow
      body = body_of(workflow, body_id)
      return found + [ BODY ] unless body

      graph = Graph.for(workflow, step)
      origin = workflow.draft_of_id || workflow.id
      found << cycle_message(workflow) if body.id == origin || graph.reaches?(body.id, origin)
      found << DEPTH if graph.up(origin) + 1 + graph.down(body.id) > MAX_DEPTH
      found << LOOP if looping?(step, graph, origin, body.id)
      found
    end

    def verify!(workflow)
      steps = Step.where(workflow_id: workflow.id).not_deleted.where(kind: "run_workflow").to_a
      steps.each do |step|
        messages = errors(step)
        next if messages.empty?

        messages.each { |message| step.errors.add(:base, message) }
        raise ActiveRecord::RecordInvalid, step
      end
      nil
    end

    # An input may read a file of this workflow's own steps only. Checked here, over the saved steps, because a copy writes
    # its steps before it can rewrite the step ids its bindings name.
    def input_step_errors(step)
      ids = Modules::PortBindings.output_step_refs(step.kind_config.to_h["inputs"]).grep(Integer).uniq
      foreign = ids - Step.where(workflow_id: step.workflow_id).not_deleted.where(id: ids).pluck(:id)
      foreign.empty? ? [] : [ "inputs read steps that are not in this workflow: #{foreign.sort.join(', ')}" ]
    end

    def unset?(step) = step.kind_run_workflow? && step.kind_config.to_h["workflow_id"].nil?

    def body_of(workflow, id)
      return nil unless workflow.scope_type == "Project" && id.is_a?(Integer)

      Workflow.active.not_drafts.find_by(id: id, scope_type: workflow.scope_type, scope_id: workflow.scope_id)
    end

    def cycle_message(workflow) = "This workflow already runs #{workflow.name}, so #{workflow.name} can't run it."

    def looping?(step, graph, origin, body_id)
      (step.kind_config.to_h.key?("for_each") && graph.up(origin).positive?) || graph.looping_from?(body_id)
    end

    # The run_workflow references of a project's live workflows, plus the one step being checked (a draft's step, or a
    # step not saved yet, is not in the stored ones).
    class Graph
      def self.for(workflow, step)
        rows = Step.unscoped.not_deleted.where(kind: "run_workflow")
                   .joins(:workflow).merge(Workflow.active.not_drafts)
                   .where(workflows: { scope_type: workflow.scope_type, scope_id: workflow.scope_id })
                   .where.not(id: step.id)
                   .pluck("steps.workflow_id", Arel.sql("steps.kind_config ->> 'workflow_id'"), Arel.sql("(steps.kind_config -> 'for_each') IS NOT NULL"))
        new(rows + [ [ workflow.draft_of_id || workflow.id, step.kind_config.to_h["workflow_id"], step.kind_config.to_h.key?("for_each") ] ])
      end

      def initialize(rows)
        @children = Hash.new { |hash, key| hash[key] = Set.new }
        @parents = Hash.new { |hash, key| hash[key] = Set.new }
        @loops = Set.new
        rows.each do |from, to, loop|
          next if to.nil?

          @children[from.to_i] << to.to_i
          @parents[to.to_i] << from.to_i
          @loops << from.to_i if loop == true
        end
      end

      def reaches?(from, target, seen = Set.new)
        return false unless seen.add?(from)

        @children[from].any? { |child| child == target || reaches?(child, target, seen) }
      end

      def down(id, seen = Set.new) = depth(@children, id, seen)

      def up(id, seen = Set.new) = depth(@parents, id, seen)

      def looping_from?(id)
        ([ id ] + descendants(id)).any? { |workflow_id| @loops.include?(workflow_id) }
      end

      private

      def descendants(id, seen = Set.new)
        @children[id].flat_map do |child|
          seen.add?(child) ? [ child ] + descendants(child, seen) : []
        end
      end

      def depth(edges, id, seen)
        return 0 unless seen.add?(id)

        edges[id].map { |next_id| 1 + depth(edges, next_id, seen.dup) }.max || 0
      end
    end
  end
end
