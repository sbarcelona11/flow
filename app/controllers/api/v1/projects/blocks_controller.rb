# frozen_string_literal: true

module Api
  module V1
    module Projects
      class BlocksController < ApplicationController
        requires_feature :workflow_action_steps
        rate_limit to: 30, within: 1.minute, only: :expand, by: -> { current_user.id },
                   with: -> { render json: { error: "Too many requests. Try again in a minute." }, status: :too_many_requests }

        rescue_from Modules::Composite::Expander::Refused do |error|
          render json: { error: error.message }, status: :unprocessable_content
        end

        rescue_from Modules::Manifest::Invalid do |error|
          render json: { error: "This block can't be read: #{error.message}" }, status: :unprocessable_content
        end

        def index
          definitions = ModuleDefinition.for_project(current_project).where(kind: "block").includes(template_install: :package_version).index_by do |definition|
            "#{definition.namespace}/#{definition.slug}@#{definition.version}"
          end
          render json: Modules::Registry.new(current_project).blocks.map { |entry|
            ModuleBlockResource.new(entry, params: { definitions: definitions }).to_h
          }
        end

        # One shipped file that fails its checks is left out rather than taking the listing down.
        def aixle
          loaded = Modules::BuiltinBlocks.loadable
          loaded.broken.each { |entry| Rails.logger.error("Built-in block #{entry.file} is broken and was left out of the listing") }
          render json: { blocks: loaded.blocks.map { |manifest| AixleBlockResource.new(manifest).to_h } }
        end

        def company
          result = Modules::CompanyLibrary.new(project: current_project, user: current_user).call
          render json: { blocks: result.entries.map { |entry| CompanyBlockResource.new(entry).to_h }, truncated: result.truncated }
        end

        # What changes for a step that moves from one version of a block to another (`Modules::PortDiff`).
        def diff
          if [ params.require(:from), params.require(:to) ].any? { |ref| Modules::Manifest.split_ref(ref)&.first == Modules::Registry::BUILTIN_NAMESPACE }
            return render json: { error: "Built-in blocks have no diff." }, status: :unprocessable_content
          end

          registry = Modules::Registry.new(current_project)
          manifests = [ params.require(:from), params.require(:to) ].map { |ref| registry.block(ref).manifest || raise(ActiveRecord::RecordNotFound) }
          render json: Modules::PortDiff.between(*manifests)
        rescue Modules::Registry::Unknown
          raise ActiveRecord::RecordNotFound
        end

        # A composite block as ordinary draft steps; nothing is saved. With `workflow_id`, the steps are also checked as a
        # Save would check them.
        def expand
          workflow = current_project.workflows.active.find(params[:workflow_id]) if params[:workflow_id].present?
          result = Modules::Composite::Expander.new(
            project: current_project, ref: params.require(:ref), bindings: bindings, workflow: workflow,
            first_index: first_index, at: position
          ).call
          render json: { steps: result.steps, warnings: result.warnings, instance: result.instance, unbound: result.unbound }
        rescue Modules::Registry::Unknown
          raise ActiveRecord::RecordNotFound
        end

        private

        def bindings
          raw = params[:bindings]
          raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : {}
        end

        def first_index = params.fetch(:first_index, 1).to_i.clamp(1, 100_000)

        def position
          raw = params[:at]
          raw.respond_to?(:permit) ? raw.permit(:x, :y).to_h : {}
        end
      end
    end
  end
end
