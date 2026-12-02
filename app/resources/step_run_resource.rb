# frozen_string_literal: true

class StepRunResource < ApplicationResource
  attributes :id, :step_id, :state, :step_note, :error_message, :error_category, :skip_reason,
             :terminal_session_id, :started_at, :completed_at, :wait_until

  # The workflow version this step launched with — null for a step that has not
  # launched, or that launched before version history existed.
  typelize "string | null"
  attribute :decision do |sr|
    sr.decision
  end

  typelize "string | null"
  attribute :revision_instruction do |sr|
    sr.revision_instruction
  end

  typelize "number | null"
  attribute :revision_of_step_run_id do |sr|
    sr.revision_of_step_run_id
  end

  typelize "number | null"
  attribute :workflow_version_number do |sr|
    sr.workflow_version&.number
  end

  typelize :boolean
  attribute :can_decide do |sr|
    params.key?(:viewer) ? Approvals::Deciders.may_act?(sr, params[:viewer]) : true
  end

  typelize "string[] | null"
  attribute :awaited_reviewers do |sr|
    Approvals::Deciders.awaited_names(sr)
  end

  typelize :string?
  attribute :step_name do |sr|
    sr.step&.name
  end

  typelize :string?
  attribute :step_instructions do |sr|
    sr.step&.instructions
  end

  typelize StepResource::KIND_TYPE
  attribute :step_kind do |sr|
    sr.step&.kind.to_s.presence || "agent"
  end

  typelize StepResource::KIND_CONFIG_TYPE
  attribute :step_kind_config do |sr|
    StepResource.kind_config_for(sr.step&.kind_config)
  end

  typelize :number?
  attribute :step_position do |sr|
    sr.step&.position
  end

  typelize :boolean
  attribute :allow_non_interactive do |sr|
    sr.step&.allow_non_interactive || false
  end

  typelize "number[]"
  attribute :depends_on_step_ids do |sr|
    sr.step&.depends_on_step_ids || []
  end

  typelize "string[]"
  attribute :depends_on_names do |sr|
    map = params[:step_name_map] || {}
    (sr.step&.depends_on_step_ids || []).filter_map { |did| map[did] }
  end

  typelize :string?
  attribute :terminal_session_state do |sr|
    sr.terminal_session&.state
  end

  # The step is marked running before its session is created, so `started_at`
  # includes the wait for a slot; the card times the step from its session's start.
  typelize "string | null"
  attribute :execution_started_at do |sr|
    sr.terminal_session&.started_at
  end

  # The session card inside a run reports the same four numbers the list row
  # does, so a run reads as the sum of its sessions rather than as a black box.
  typelize :string?
  attribute :agent_type do |sr|
    sr.terminal_session&.agent_type
  end

  typelize :number
  attribute :total_tokens do |sr|
    sr.terminal_session&.total_tokens.to_i
  end

  typelize :number
  attribute :cost_cents do |sr|
    sr.terminal_session&.cost_cents.to_i
  end

  typelize :string?
  attribute :initial_prompt do |sr|
    sr.terminal_session&.initial_prompt
  end

  typelize :string?
  attribute :websocket_url do |sr|
    ts = sr.terminal_session
    # Gated on `ready?`, not the looser `active?` — the container only registers
    # its traefik route inside `exec`, which is what flips the session to
    # "ready". Handing out the URL any earlier (e.g. "not_started"/"running")
    # points the terminal at a route that doesn't exist yet and it 404s.
    next nil unless ts&.route_token.present? && ts.ready?
    next nil unless ts.visible_to?(params[:viewer])

    surface = owned_by_viewer?(ts) ? "tty" : "view"
    ContainerTicket.append("#{params.dig(:traefik, :ws_base)}/t/#{ts.route_token}/#{surface}/ws",
                           user: params[:viewer], session: ts)
  end

  # The terminal is up but its owner keeps live sessions to themselves, so
  # `websocket_url` stays nil for good — not just until the container is ready.
  typelize :boolean
  attribute :live_view_private do |sr|
    ts = sr.terminal_session
    ts&.route_token.present? && ts.ready? && !ts.visible_to?(params[:viewer])
  end

  typelize :string?
  attribute :upload_url do |sr|
    ts = sr.terminal_session
    next nil unless ts&.route_token.present? && ts.ready?
    next nil unless owned_by_viewer?(ts)

    ContainerTicket.append("#{params.dig(:traefik, :http_base)}/t/#{ts.route_token}/upload",
                           user: params[:viewer], session: ts)
  end

  typelize :string?
  attribute :ide_url do |sr|
    ts = sr.terminal_session
    next nil unless ts&.route_token.present? && ts.ready?
    next nil if ts.mode == "non_interactive"
    # The IDE is a shell in the owner's container; nobody else gets it.
    next nil unless owned_by_viewer?(ts)

    http_base = params.dig(:traefik, :http_base)
    vscode_params = { folder: "/workspace", skipWelcome: "true" }
    token = ts.metadata&.dig("vscode_token")
    vscode_params[:tkn] = token if token.present?
    vscode_url = "#{http_base}/t/#{ts.route_token}/ide/?#{vscode_params.to_query}"

    ContainerTicket.append("#{http_base}/t/#{ts.route_token}/fs/preload?#{{ to: vscode_url }.to_query}",
                           user: params[:viewer], session: ts)
  end

  typelize "{ targetType: string; serverName: string | null; toolName: string | null; effect: string; outcome: string | null; durationMs: number | null; error: string | null } | null"
  attribute :action_call do |sr|
    call = sr.action_calls.max_by(&:id)
    next nil unless call

    { target_type: call.target_type, server_name: call.server_name, tool_name: call.target_name,
      effect: call.effect, outcome: call.outcome, duration_ms: call.duration_ms, error: call.error }
  end

  typelize "{ state: string; deadlineAt: string; polls: number; queued: boolean } | null"
  attribute :action_job do |sr|
    job = sr.action_jobs.max_by(&:id)
    next nil unless job

    { state: job.state, deadline_at: job.deadline_at, polls: job.polls, queued: job.state == "queued" }
  end

  # The run a Run a workflow node started, to open from the parent's page.
  typelize "Array<{ id: number; workflowName: string | null; state: string }>"
  attribute :child_runs do |sr|
    next [] unless sr.step&.kind_run_workflow?

    sr.child_runs.sort_by(&:id).map { |child| { id: child.id, workflow_name: child.workflow&.name, state: child.displayed_state.to_s } }
  end

  typelize "{ total: number; completed: number; failed: number; running: number; waiting: number; notStarted: number; cancelled: number; items: Array<{ index: number; key: string; status: 'completed' | 'failed' | 'running' | 'waiting' | 'not_started' | 'cancelled'; runId: number | null; runPath: string | null }> } | null"
  attribute :loop_summary do |sr|
    next nil unless sr.loop_items.is_a?(Array) && sr.step&.kind_run_workflow?

    project = sr.workflow_run.project
    Workflows::LoopSummary.of(sr, run_path: lambda { |run|
      Rails.application.routes.url_helpers.company_project_workflow_run_path(project, run, company_slug: project.company.slug)
    })
  end

  typelize "'then' | 'else' | null"
  attribute :branch_verdict do |sr|
    sr.branch_verdict
  end

  typelize "number | null"
  attribute :budget_cents do |sr|
    sr.budget_cents
  end

  typelize "number | null"
  attribute :budget_spent_cents do |sr|
    sr.budget_cents && (params[:budget_spend] || {}).fetch(sr.step_id, 0)
  end

  typelize "{ scope: string; capCents: number; spentCents: number } | null"
  attribute :budget_stop do |sr|
    marker = sr.terminal_session&.metadata&.dig(TerminalSession::BUDGET_STOP_KEY)
    next nil unless marker.is_a?(Hash)

    { scope: marker["scope"], cap_cents: marker["cap_cents"], spent_cents: marker["spent_cents"] }
  end

  # == Suspend and restore (Sessions::Suspension) ==

  # The owner of the step's live interactive session may suspend it.
  typelize :boolean
  attribute :suspendable do |sr|
    ts = sr.terminal_session
    ts.present? && ts.container_up? && owned_by_viewer?(ts) && Sessions::Suspension.supported?(ts)
  end

  # A suspended step its session's owner can restore, and until when.
  typelize :boolean
  attribute :restorable do |sr|
    ts = sr.terminal_session
    sr.suspended? && ts.present? && owned_by_viewer?(ts) && Sessions::Suspension.restorable?(ts)
  end

  typelize "string | null"
  attribute :restore_expires_at do |sr|
    sr.suspended? ? sr.terminal_session&.restore_expires_at : nil
  end

  # Every session the step ran in, newest first: more than one once it was suspended
  # and restored.
  typelize "number[]"
  attribute :session_ids do |sr|
    sr.terminal_session&.restored_from_session_id ? sr.session_history.map(&:id) : Array(sr.terminal_session_id)
  end

  typelize "SubStepRun[]"
  attribute :sub_step_runs do |sr|
    sr.sub_step_runs
      .sort_by { |ssr| ssr.sub_step&.position || 0 }
      .map { |ssr| SubStepRunResource.new(ssr).to_h }
  end

  private

  def owned_by_viewer?(session)
    params[:viewer].present? && session.user_id == params[:viewer].id
  end
end
