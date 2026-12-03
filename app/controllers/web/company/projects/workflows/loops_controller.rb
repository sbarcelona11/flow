# frozen_string_literal: true

class Web::Company::Projects::Workflows::LoopsController < Web::Company::Projects::ApplicationController
  requires_feature :workflow_control_nodes
  rate_limit to: 20, within: 1.minute, only: :create, by: -> { current_user.id },
             with: -> { render json: { error: "Too many new loops. Try again in a minute." }, status: :too_many_requests }
  rate_limit to: 60, within: 1.minute, only: :preview, name: "previews", by: -> { current_user.id },
             with: -> { render json: { error: "Too many previews. Try again in a minute." }, status: :too_many_requests }

  class BadRequest < StandardError; end

  ITEM_FIELDS = %i[step_id file context].freeze

  rescue_from ::Workflows::LoopExtractor::Invalid, BadRequest do |error|
    render json: { error: error.message }, status: :unprocessable_content
  end

  def preview
    render json: { plan: plan_json(extractor.plan) }
  end

  def create
    result = extractor.call
    render json: { bodyId: result[:body].id, nodeStepId: result[:node].id, plan: plan_json(result[:plan]) }, status: :created
  end

  private

  def extractor
    ::Workflows::LoopExtractor.new(workflow: workflow, step_ids: step_ids, items: items, name: text_param(:name),
                                 item_key: text_param(:item_key), user: current_user)
  end

  def workflow
    Workflow.editable_for_project(current_project).find(params[:workflow_id])
  end

  def step_ids
    raw = params[:step_ids]
    raise BadRequest, "step_ids must be a list of step ids." unless raw.is_a?(Array) && raw.all? { |id| id.is_a?(String) || id.is_a?(Integer) }

    raw
  end

  def items
    raw = params[:items]
    raise BadRequest, "items must be an object." unless raw.respond_to?(:permit)

    raw.permit(*ITEM_FIELDS).to_h
  end

  def text_param(key)
    value = params[key]
    raise BadRequest, "#{key} must be text." unless value.nil? || value.is_a?(String)

    value
  end

  # Only the plan's fixed field names are camelized. Maps keyed by what the user named (kind_config, port_bindings,
  # branch_dependencies, bound_to) keep their keys, so they still join with the `key` and `name` values beside them.
  def plan_json(plan)
    {
      bodySteps: plan.body_steps.map { |entry| entry.to_h { |field, value| [ field.to_s.camelize(:lower), value ] } },
      bodyInputs: plan.body_inputs.map { |input| input.to_h { |field, value| [ field.to_s.camelize(:lower), value ] } },
      node: { kindConfig: plan.node[:kind_config], position: plan.node[:position] },
      collects: plan.collects.map { |entry| entry.to_h { |field, value| [ field.to_s.camelize(:lower), value ] } },
      dependencies: plan.dependencies,
      repoints: plan.repoints.map { |entry| entry.to_h { |field, value| [ field.to_s.camelize(:lower), value ] } },
      warnings: plan.warnings
    }
  end
end
