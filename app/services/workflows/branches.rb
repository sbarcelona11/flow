# frozen_string_literal: true

module Workflows
  # Which steps of a run sit on a condition branch that was not taken.
  # `graph` is the RunGraph shape (string step ids); `verdicts` maps a condition
  # step id to "then" or "else". A step dies when a dependency is dead or hangs
  # off the wrong branch, unless it is also reached through a live path that
  # passed through a taken branch edge of that same condition (a join).
  class Branches
    Node = Struct.new(:cause, :via)

    # Only the graph frozen at enqueue counts: PrepareStepListActivity reads the live
    # steps, so a step added or rewired afterwards is not in it and is dead. A run
    # enqueued before step graphs existed has none and gets no branch logic.
    def self.for_run(workflow_run)
      graph = workflow_run.step_graph
      return new(graph: nil, verdicts: {}) if graph.nil?

      condition_ids = graph.select { |_, node| node["condition"] }.keys.map(&:to_i)
      verdicts = workflow_run.step_runs.with_state(:completed).where(step_id: condition_ids).order(:id)
                             .pluck(:step_id, :branch_verdict).to_h.compact
      new(graph:, verdicts:)
    end

    def initialize(graph:, verdicts:)
      @graph = graph&.transform_keys(&:to_s)
      @verdicts = verdicts
      @nodes = {}
      @visiting = {}
    end

    def dead_cause(step_id)
      return nil unless @graph
      return step_id.to_i unless @graph.key?(step_id.to_s)

      node(step_id.to_i).cause
    end

    def reason(step_id)
      cause = dead_cause(step_id)
      return nil unless cause
      return "Step not in this run's frozen graph" if cause == step_id.to_i && !@graph.key?(step_id.to_s)

      "Branch not taken (#{@graph.dig(cause.to_s, 'name')})"
    end

    private

    def node(id)
      return nil unless @graph.key?(id.to_s)
      return @nodes[id] if @nodes.key?(id)
      return Node.new(id, []) if @visiting[id] # a cycle cannot be saved; fail closed

      @visiting[id] = true
      begin
        @nodes[id] = evaluate(id)
      ensure
        @visiting.delete(id)
      end
    end

    # Keys are step ids; "07" is 7, and two keys for one id that disagree never match a verdict.
    def canonical_branches(raw)
      Hash(raw).each_with_object({}) do |(key, branch), memo|
        id = key.to_s.to_i
        memo[id] = memo.key?(id) && memo[id] != branch ? :conflict : branch
      end
    end

    def evaluate(id)
      entry = @graph[id.to_s]
      branches = canonical_branches(entry["branches"])
      dead_causes = []
      live_vias = []

      (Array(entry["deps"]).map(&:to_i) | branches.keys).each do |dep|
        dep_node = node(dep.to_i)
        next unless dep_node

        branch = branches[dep]
        if dep_node.cause
          dead_causes << dep_node.cause
        elsif branches.key?(dep)
          if @graph.dig(dep.to_s, "condition") && @verdicts[dep] == branch
            live_vias.concat(dep_node.via + [ [ dep, branch ] ])
          else
            dead_causes << dep
          end
        else
          live_vias.concat(dep_node.via)
        end
      end

      joined = live_vias.map(&:first).to_set
      cause = dead_causes.find { |c| !joined.include?(c) }
      Node.new(cause, cause ? [] : live_vias.uniq)
    end
  end
end
