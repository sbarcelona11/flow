# frozen_string_literal: true

class Web::Company::Projects::Workflows::LoopBodiesController < Web::Company::Projects::ApplicationController
  rate_limit to: 60, within: 1.minute, by: -> { current_user.id },
             with: -> { render json: { error: "Too many requests. Try again in a minute." }, status: :too_many_requests }

  def show
    step_id = params[:step_id]
    return render_not_found unless step_id.is_a?(String) || step_id.is_a?(Integer)

    node = Workflow.editable_for_project(current_project).find(params[:workflow_id])
                   .steps.not_deleted.where(kind: "run_workflow").find(step_id)
    return render_not_found unless ::Workflows::ForEach.present?(node.kind_config)

    body_id = node.kind_config["workflow_id"]
    body = Workflow.visible_for_project(current_project).find_by(id: body_id)
    render json: body ? available(body) : { bodyId: body_id, name: nil, available: false, steps: [], editPath: nil }
  end

  private

  def available(body)
    { bodyId: body.id, name: body.name, available: true, editPath: builder_company_project_workflow_path(current_project, body),
      steps: body.steps.not_deleted.reorder(:position).map { |step| outline(step) } }
  end

  def outline(step)
    { key: step.id.to_s, name: step.name, kind: step.kind.to_s, position: step.canvas_position, dependsOn: step.depends_on_step_ids.map(&:to_s) }
  end
end
