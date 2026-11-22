# frozen_string_literal: true

module Modules
  # What changes for a step when its block moves from one manifest to another (design D8): ports added, removed or
  # retyped, settings added, removed or newly required, a raised effect, and a different connection or executor. A
  # change is breaking when a step that fits the old block may no longer fit the new one.
  module PortDiff
    module_function

    # @return [Hash] `{changes: [{kind:, name:, from:, to:, breaking:}], breaking: Boolean}`
    def between(old_manifest, new_manifest)
      changes = ports(old_manifest, new_manifest, "in") + ports(old_manifest, new_manifest, "out") +
                settings(old_manifest, new_manifest) + effect(old_manifest, new_manifest) +
                uses(old_manifest, new_manifest) + executor(old_manifest, new_manifest)
      { changes: changes, breaking: changes.any? { |change| change[:breaking] } }
    end

    def ports(old_manifest, new_manifest, direction)
      before = old_manifest.ports.to_h.fetch(direction, {}).to_h
      after = new_manifest.ports.to_h.fetch(direction, {}).to_h
      added = (after.keys - before.keys).sort.map { |name| change("#{direction}_added", name, nil, after[name], false) }
      removed = (before.keys - after.keys).sort.map { |name| change("#{direction}_removed", name, before[name], nil, true) }
      retyped = (before.keys & after.keys).sort.reject { |name| before[name] == after[name] }
                                          .map { |name| change("#{direction}_retyped", name, before[name], after[name], true) }
      added + removed + retyped
    end

    def settings(old_manifest, new_manifest)
      before, before_required = setting_names(old_manifest)
      after, after_required = setting_names(new_manifest)
      added = (after - before).sort.map { |name| change("setting_added", name, nil, nil, after_required.include?(name)) }
      removed = (before - after).sort.map { |name| change("setting_removed", name, nil, nil, true) }
      required = (before & after).sort.select { |name| after_required.include?(name) && before_required.exclude?(name) }
                                 .map { |name| change("setting_now_required", name, nil, nil, true) }
      added + removed + required
    end

    def setting_names(manifest)
      config = manifest.config.is_a?(Hash) ? manifest.config : {}
      properties = config["properties"].is_a?(Hash) ? config["properties"].keys.map(&:to_s) : []
      [ properties, Array(config["required"]).map(&:to_s) ]
    end

    # A step that already sends with an approval keeps its guard, but nothing here knows the step, so a raise to an
    # effect that needs an approval is breaking; Governance decides when a step is moved.
    def effect(old_manifest, new_manifest)
      from = old_manifest.effect
      to = new_manifest.effect
      return [] if to.nil? || from == to || (from && Actions::Effect.at_least?(from, to))

      [ change("effect_raised", nil, from, to, Actions::Effect.needs_approval?(to)) ]
    end

    def uses(old_manifest, new_manifest)
      return [] if old_manifest.uses.to_h == new_manifest.uses.to_h

      [ change("uses_changed", nil, uses_label(old_manifest.uses), uses_label(new_manifest.uses), true) ]
    end

    def uses_label(uses)
      uses = uses.to_h
      [ uses["connection"] || uses["capability"], uses["operation"] ].compact.join(" / ").presence
    end

    def executor(old_manifest, new_manifest)
      return [] if old_manifest.executor == new_manifest.executor

      [ change("executor_changed", nil, old_manifest.executor, new_manifest.executor, true) ]
    end

    def change(kind, name, from, to, breaking) = { kind: kind, name: name, from: from, to: to, breaking: breaking }
  end
end
