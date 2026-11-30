# frozen_string_literal: true

module Workflows
  # Which condition branches each step sits behind, over the saved graph with every
  # condition taking both branches. A step that carries both branches of one
  # condition is a join.
  module BranchPaths
    module_function

    # @return [Hash{Integer => Set<[Integer, String]>}] step id => the `[condition id, branch]` pairs on its way
    def static(steps)
      graph = steps.to_h do |step|
        branches = Hash(step.branch_dependencies).to_h { |key, branch| [ key.to_s.to_i, branch.to_s ] }
        [ step.id, { deps: Array(step.depends_on_step_ids).map(&:to_i), branches: branches } ]
      end
      compute(graph)
    end

    # @param graph [Hash{key => {deps: [key], branches: {key => "then"|"else"}}}]
    def compute(graph)
      memo = {}
      graph.each_key { |key| via(key, graph, memo, {}) }
      memo
    end

    # Every step the given one runs after, directly or not.
    def upstream(steps)
      deps = steps.to_h { |step| [ step.id, Array(step.depends_on_step_ids).map(&:to_i) ] }
      deps.keys.to_h do |id|
        seen = Set.new
        queue = deps[id].dup
        while (current = queue.shift)
          queue.concat(deps.fetch(current, [])) if seen.add?(current)
        end
        [ id, seen ]
      end
    end

    def via(key, graph, memo, visiting)
      return memo[key] if memo.key?(key)
      return Set.new if visiting[key] || !graph.key?(key)

      visiting[key] = true
      entry = graph.fetch(key)
      result = Set.new
      entry[:deps].each do |dep|
        result.merge(via(dep, graph, memo, visiting))
        result << [ dep, entry[:branches][dep] ] if entry[:branches][dep]
      end
      visiting.delete(key)
      memo[key] = result
    end
    private_class_method :via
  end
end
