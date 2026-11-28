# frozen_string_literal: true

module Api
  module V1
    module Projects
      class BlocksController < ApplicationController
        requires_feature :workflow_action_steps
        rate_limit to: 30, within: 1.minute, only: :expand, by: -> { current_user.id },
                   with: -> { render json: { error: "Too many requests. Try again in a minute." }, status: :too_many_requests }

        rate_limit to: 120, within: 1.minute, only: :port_check, name: "port_check", by: -> { current_user.id },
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
          stored = ActiveModel::Type::Boolean.new.cast(params[:store_bindings])
          return render json: { error: "store_bindings needs a workflow_id." }, status: :unprocessable_content if stored && params[:workflow_id].blank?

          workflow = current_project.workflows.active.find(params[:workflow_id]) if params[:workflow_id].present?
          result = Modules::Composite::Expander.new(
            project: current_project, ref: params.require(:ref), bindings: bindings, workflow: workflow,
            first_index: first_index, at: position, stored: stored
          ).call
          render json: { steps: result.steps, warnings: result.warnings, instance: result.instance, unbound: result.unbound }
        rescue Modules::Registry::Unknown
          raise ActiveRecord::RecordNotFound
        end

        PORT_CHECK_MAX_PAIRS = 50
        PORT_CHECK_MAX_LENGTH = 255

        def port_check
          pairs = params[:pairs]
          unless pairs.is_a?(Array) && pairs.size.between?(1, PORT_CHECK_MAX_PAIRS)
            return render json: { error: "Send between 1 and #{PORT_CHECK_MAX_PAIRS} pairs." }, status: :unprocessable_content
          end

          malformed = pairs.index { |pair| !valid_port_pair?(pair) }
          if malformed
            return render json: { error: "Pair #{malformed + 1} is not valid: it needs text values for from, to and file, and json_argument must be true or false." },
                          status: :unprocessable_content
          end

          verdicts = pairs.map do |pair|
            Modules::PortTypes.check_binding(pair[:from].presence, pair[:to].presence, file: pair[:file].presence,
                                                                              whole_argument: pair[:json_argument] == true)
          end
          render json: { verdicts: verdicts.map(&:to_h) }
        end

        private

        def valid_port_pair?(pair)
          return false unless pair.respond_to?(:permit)

          raw = pair.to_unsafe_h
          flag = raw["json_argument"]
          return false unless flag.nil? || [ true, false ].include?(flag)

          raw.slice("from", "to", "file").all? do |_key, value|
            value.nil? || (value.is_a?(String) && value.length <= PORT_CHECK_MAX_LENGTH && !value.include?("\u0000"))
          end
        end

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
