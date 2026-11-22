# frozen_string_literal: true

# Packages are the unit templates distribute: connectors, modules and workflows.
# See docs/superpowers/plans/2026-11-23-automations-p6-module-catalog.md.
module Packages
  LIMITS = {
    connectors: 20,
    operations: 500,
    modules: 200,
    dependency_depth: 5,
    packages_per_resolution: 20
  }.freeze
end
