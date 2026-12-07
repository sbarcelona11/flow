# frozen_string_literal: true

class Web::Company::Projects::WorkflowRunsController < Web::Company::Projects::ApplicationController
  MAX_EDITABLE_FILES_SENT = 20
  MAX_EDITABLE_BYTES_SENT = 1024 * 1024

  # Runs and sessions are one list now — this route only exists so old links and
  # bookmarks land somewhere sensible.
  def index
    redirect_to company_project_sessions_path(current_project, type: "run")
  end

  def show
    run = WorkflowRun.where(project: current_project)
                     .includes(
                       step_runs: [ { sub_step_runs: :sub_step }, :step, :terminal_session, :workflow_version, :action_jobs,
                                    { action_calls: [ :mcp_server, :tool, { api_operation: :api_connector } ] } ],
                       workflow: :steps,
                       workflow_run_assets: { produced_by_step_run: :step }
                     )
                     .find(params[:id])
    ActiveRecord::Associations::Preloader.new(records: run.step_runs.select { |sr| sr.step&.kind_run_workflow? },
                                              associations: { child_runs: [ :workflow, { step_runs: :terminal_session } ] }).call

    render inertia: "Projects/WorkflowRuns/ShowPage", props: {
      project: project_props,
      run: WorkflowRunResource.new(run, params: { viewer: current_user }.merge(budget_params(run))).to_h,
      assets: run.workflow_run_assets.map { |wra| WorkflowRunAssetResource.new(wra).to_h },
      editable_assets: editable_assets_props(run),
      approval_reviews: -> { approval_reviews_props(run) },
      cable_stream: inertia_cable_stream(run),
      canvas: InertiaRails.defer(group: "canvas") { canvas_props(run) }
    }
  end

  # Polled by the product tour to tell the member when their first run is done.
  def status
    run = current_project.workflow_runs.find(params[:id])
    render json: { id: run.id, state: run.state, finished: run.ended? }
  end

  def create
    workflow = Workflow.editable_for_project(current_project).find(workflow_run_params[:workflow_id])
    if impersonated? && Actions::FileLinks.used_by?(workflow)
      return redirect_back(fallback_location: company_project_workflow_runs_path(current_project),
                           alert: "Starting a workflow that creates public file links needs the person's own session, not an impersonated one.")
    end

    run = WorkflowService.start(
      workflow: workflow,
      project: current_project,
      user: current_user,
      source: :web,
      mode: workflow_run_params[:mode]&.to_sym || :interactive,
      overrides: workflow_run_params[:step_overrides] || {},
      input_asset_ids: workflow_run_params[:input_asset_ids] || [],
      repository_ids: workflow_run_params[:repository_ids] || [],
      agent_runtime: workflow_run_params[:agent_runtime],
      requested_model: workflow_run_params[:requested_model],
      **inputs_pick(workflow),
      **runner_pick
    )

    if run.persisted?
      redirect_to company_project_workflow_run_path(current_project, run)
    else
      redirect_back(
        fallback_location: company_project_workflow_runs_path(current_project),
        inertia: { errors: run.errors },
        alert: WorkflowService.error_sentence(run) || "Could not start the workflow run."
      )
    end
  end

  def cancel
    run = current_project.workflow_runs.find(params[:id])
    WorkflowService.cancel(run: run)
    redirect_to company_project_workflow_run_path(current_project, run)
  end

  def approve_step
    run = current_project.workflow_runs.find(params[:id])
    current_step = resolve_step_run(run)
    alert = nil
    if current_step&.approval?
      result = WorkflowService.resolve_approval(step_run: current_step, user: current_user, decision: :approve, note: params[:note])
      alert = result[:error] unless result[:ok]
    elsif current_step&.step&.kind_wait?
      alert = WorkflowService::WAIT_STEP_APPROVAL_REFUSAL
    elsif current_step&.step&.kind_action?
      alert = WorkflowService::ACTION_STEP_APPROVAL_REFUSAL
    elsif current_step
      if run.controllable_by?(current_user)
        WorkflowService.approve_step(step_run: current_step)
      else
        alert = run.not_yours_message
      end
    end
    redirect_to company_project_workflow_run_path(current_project, run), alert: alert
  end

  def approve_items
    run = current_project.workflow_runs.find(params[:id])
    step_run = run.step_runs.find_by(id: params[:step_run_id])
    items = bulk_items_param
    return head :unprocessable_entity unless items && step_run&.step&.kind_run_workflow? && step_run.loop_items.is_a?(Array)

    result = Workflows::BulkApproval.call(step_run: step_run, user: current_user, items: items, note: params[:note].to_s.truncate(1000))
    flash_key, message = bulk_approval_flash(result, items.size)
    redirect_to company_project_workflow_run_path(current_project, run), flash_key => message
  rescue Workflows::BulkApproval::TooMany
    head :unprocessable_entity
  end

  def reject_step
    run = current_project.workflow_runs.find(params[:id])
    current_step = resolve_step_run(run)
    alert = nil
    if current_step&.approval?
      result = WorkflowService.resolve_approval(step_run: current_step, user: current_user, decision: :reject, note: params[:note])
      alert = result[:error] unless result[:ok]
    elsif current_step&.step&.kind_action?
      alert = WorkflowService::ACTION_STEP_APPROVAL_REFUSAL
    elsif current_step
      alert = "Only approval steps can be rejected."
    end
    redirect_to company_project_workflow_run_path(current_project, run), alert: alert
  end

  def revise_step
    run = current_project.workflow_runs.find(params[:id])
    step_run = resolve_step_run(run)
    alert = revise_refusal(step_run) if step_run
    options = alert ? { alert: alert, inertia: { errors: { revise_step: alert } } } : {}
    redirect_to company_project_workflow_run_path(current_project, run), **options
  end

  def edit_output
    run = current_project.workflow_runs.find(params[:id])
    step_run = run.step_runs.find_by(id: params[:step_run_id])
    asset = run.workflow_run_assets.find_by(id: params[:asset_id])
    alert = WorkflowService.edit_approval_output(step_run: step_run, asset: asset, user: current_user, content: params[:content].to_s)[:error] if step_run && asset
    options = alert ? { alert: alert, inertia: { errors: { edit_output: alert } } } : {}
    redirect_to company_project_workflow_run_path(current_project, run), **options
  end

  def retry_step
    run = current_project.workflow_runs.find(params[:id])
    step_run = resolve_step_run(run) || run.latest_failed_step_run

    if step_run&.retryable?
      result = WorkflowService.retry_step(step_run: step_run,
                                          confirm_resend: ActiveModel::Type::Boolean.new.cast(params[:confirm_resend]) || false)
      # A retry on an already-closed run starts a brand-new run (result[:run]);
      # a live in-place retry stays on the same run.
      redirect_to company_project_workflow_run_path(current_project, result[:run] || run),
        alert: (result[:error] unless result[:ok]), notice: result[:notice]
    else
      redirect_to company_project_workflow_run_path(current_project, run)
    end
  end

  def skip_step
    run = current_project.workflow_runs.find(params[:id])
    current_step = resolve_step_run(run)
    alert = WorkflowService.skip_step(step_run: current_step, user: current_user, reason: params[:reason]).to_h[:error] if current_step
    redirect_to company_project_workflow_run_path(current_project, run), alert: alert
  end

  private

  def bulk_items_param
    raw = params[:items]
    return unless raw.is_a?(Array) && raw.any? && raw.all? { |item| item.is_a?(ActionController::Parameters) }

    items = raw.map { |item| { approval_step_run_id: item[:approval_step_run_id], token: item[:token] } }
    items if items.all? { |item| (item[:approval_step_run_id].is_a?(String) || item[:approval_step_run_id].is_a?(Integer)) && item[:token].is_a?(String) }
  end

  def bulk_approval_flash(result, total)
    skipped = result[:skipped]
    text = "Approved #{result[:approved]} of #{total}."
    if skipped.any?
      shown = skipped.first(5).map { |entry| "#{entry[:key].presence || 'an unlisted item'} (#{entry[:reason]})" }
      more = skipped.size > shown.size ? ", and #{skipped.size - shown.size} more" : ""
      text += " #{skipped.size} skipped: #{shown.join(', ')}#{more}."
    end
    [ result[:approved].positive? ? :notice : :alert, text.truncate(500) ]
  end

  def revise_refusal(step_run)
    return "Only approval steps can ask for another version." unless step_run.approval?

    WorkflowService.resolve_approval(step_run: step_run, user: current_user, decision: :revise,
                                     instruction: params[:instruction])[:error]
  end

  # The ledger is read once per request and handed to the resources, so a page of many steps costs two reads.
  def budget_params(run)
    return {} unless run.budget_cents || run.step_runs.any? { |sr| sr.budget_cents }

    { budget_spend: Budgets::Ledger.spend_by_step(run), budget_run_spent: Budgets::Ledger.run_spent_cents(run.id) }
  end

  def canvas_props(run)
    workflow = run.workflow
    steps = workflow.visible_steps
    ActiveRecord::Associations::Preloader.new(records: steps, associations: %i[sub_steps resource_links]).call
    { steps: steps.map { |s| StepResource.new(s).to_h }, workflow_id: workflow.id,
      ran_current_version: Workflows::RunOverlay.ran_current_version(workflow, run.step_runs) }
  end

  # The approvals each For each of this run waits on, keyed by the For each's step run, for the loops that have an item
  # waiting. The items come from the step run's own children, never from the request.
  def approval_reviews_props(run)
    asset_url = lambda do |child, asset|
      download_api_v1_project_workflow_run_workflow_run_asset_path(project_id: child.project_id, workflow_run_id: child.id, id: asset.id)
    end
    budget = Workflows::ApprovalReview.budget
    run.step_runs.select { |sr| sr.step&.kind_run_workflow? && sr.loop_items.is_a?(Array) }.filter_map do |step_run|
      next unless Workflows::LoopSummary.of(step_run, run_path: ->(_run) { nil })[:waiting].positive?

      entries = Workflows::ApprovalReview.of(step_run, user: current_user, asset_url: asset_url, budget: budget)
      [ step_run.id, entries ] if entries.any?
    end.to_h
  end

  # Asset text goes only to someone who may decide the approval, only while it is
  # open for editing, only as valid UTF-8, and within a per-render budget so a
  # page refresh never reads an unbounded amount of storage.
  def editable_assets_props(run)
    budget = { files: MAX_EDITABLE_FILES_SENT, bytes: MAX_EDITABLE_BYTES_SENT }
    run.step_runs.select { |sr| sr.waiting_input? && sr.approval? && sr.step.approval_allow_edit? && Approvals::Deciders.may_decide?(sr, current_user) }.flat_map do |step_run|
      editable_outputs(run, step_run).filter_map { |asset| editable_asset_row(run, step_run, asset, budget) }
    end
  end

  def editable_asset_row(run, step_run, asset, budget)
    return if budget[:files] <= 0 || asset.file.size > budget[:bytes]

    content = asset.file.read.to_s.dup.force_encoding(Encoding::UTF_8)
    budget[:files] -= 1
    budget[:bytes] -= content.bytesize
    return unless content.valid_encoding?

    original = asset.supersedes
    {
      step_run_id: step_run.id, id: asset.id, name: asset.name, content: content,
      edited_by: asset.edited_by&.then { |u| u.name.presence || u.email }, edited_at: asset.edited_at,
      original_url: original && asset.edited_at && original_asset_path(run, original)
    }
  end

  # The newest row of each name among what this approval's direct dependencies
  # produced: a same-name file from any other step must not hide theirs.
  def editable_outputs(run, step_run)
    producer_ids = run.step_runs.select { |sr| step_run.step.depends_on_step_ids.include?(sr.step_id) }.map(&:id)
    run.workflow_run_assets.where(produced_by_step_run_id: producer_ids).includes(:edited_by, :supersedes)
       .group_by(&:name).values.map { |rows| rows.max_by(&:id) }.select { |asset| editable_text?(asset) }
  end

  def editable_text?(asset)
    WorkflowService::EDITABLE_OUTPUT_EXTENSIONS.include?(File.extname(asset.name).downcase) &&
      asset.file.present? && asset.file.size <= WorkflowService::MAX_EDITED_OUTPUT_BYTES
  end

  def original_asset_path(run, original)
    download_api_v1_project_workflow_run_workflow_run_asset_path(
      project_id: run.project_id, workflow_run_id: run.id, id: original.id
    )
  end

  # The generic "You are not authorized" flash is right for a role denial and
  # wrong here: nothing about the person's role changed, they are simply not the
  # one running this. Say so, and land them back on the run instead of wherever
  # they came from.
  def user_not_authorized
    run = accessible_run
    return super if run.nil? || run.controllable_by?(current_user)
    # A read-only member is refused for their role, not for whose run this is —
    # telling them "it isn't yours" would imply that starting it themselves
    # would have helped.
    return super if read_only_in?(run.project)

    redirect_to company_project_workflow_run_path(run.project, run),
      alert: run.not_yours_message
  end

  # Deliberately re-looked-up (not #current_project): this runs from a rescue
  # handler, where the action's own lookup may never have happened, and a
  # missing/unreachable project must fall back to the generic flash rather than
  # raise inside the handler.
  def accessible_run
    project = Project.for_user(current_user).find_by(id: params[:project_id])
    project&.workflow_runs&.find_by(id: params[:id])
  end

  def read_only_in?(project)
    membership = current_user.active_memberships.find { |m| m.company_id == project.company_id }
    membership.nil? || membership.viewer?
  end

  # A DAG run can have more than one step active at once, so the client names
  # which one it means. Falls back to the old single-"current step" behavior
  # for callers that don't pass it.
  def resolve_step_run(run)
    return run.step_runs.find(params[:step_run_id]) if params[:step_run_id].present?

    run.current_step_run
  end

  # Sent only when the drawer's "Runs on" select is shown; null is a pick of
  # hosted. Absent, the run takes its workflow's runner (DESIGN.md §3.3).
  def runner_pick
    run_params = params.require(:workflow_run)
    run_params.key?(:runner_id) ? { runner_id: run_params[:runner_id].presence } : {}
  end

  def inputs_pick(workflow)
    declared = Workflows::RunInputs.declared(workflow)
    return {} if declared.empty?

    raw = params.require(:workflow_run)
    given = raw[:inputs].respond_to?(:permit) ? raw[:inputs] : ActionController::Parameters.new
    records = declared.select { |input| input.type == Modules::PortTypes::RECORD }.map(&:name)
    structured = given.to_unsafe_h.slice(*records)
    { inputs: given.permit(*declared.map(&:name)).to_h.merge(structured) }
  end

  def workflow_run_params
    permitted = params.require(:workflow_run).permit(:workflow_id, :mode, :agent_runtime, :requested_model, input_asset_ids: [], repository_ids: [])
    permitted[:step_overrides] = normalized_step_overrides(params[:workflow_run][:step_overrides])
    permitted
  end

  # step_overrides is a free-form JSONB map {step_id => override}. Build an
  # explicit schema instead of passing to_unsafe_h through: keys must be integer
  # step IDs, and `auto_run` is the ONLY field the engine ever reads from an
  # override (workflow_run#step_auto_run?, WorkflowService#validate_mode!,
  # PrepareStepListActivity). Anything else is dropped so no unfiltered value
  # reaches the workflow engine (F16).
  def normalized_step_overrides(raw)
    return {} unless raw.respond_to?(:to_unsafe_h)

    raw.to_unsafe_h.each_with_object({}) do |(step_id, override), acc|
      next unless step_id.to_s.match?(/\A\d+\z/) && override.is_a?(Hash)

      clean = {}
      clean["auto_run"] = ActiveModel::Type::Boolean.new.cast(override["auto_run"]) if override.key?("auto_run")
      acc[step_id.to_s] = clean
    end
  end
end
