# frozen_string_literal: true

module Workflows
  # The state of one run, placed on the steps of the workflow the builder shows. A draft's
  # steps are copies whose origin_step_id is the live step's id (WorkflowDrafts), so a draft
  # test run lands on the live canvas and a live run on the draft's.
  class RunOverlay
    RECENT_LIMIT = 10

    Overlay = Data.define(:run, :draft_test, :step_runs, :canvas_step_ids, :reviewer_names, :assets, :cable_stream, :ran_current_version)

    # The runs the shown workflow may overlay: its own, its open draft's, and, for a draft,
    # its live workflow's.
    def self.runs(project, shown)
      ids = shown.draft? ? [ shown.id, shown.draft_of_id ] : [ shown.id, shown.open_draft&.id ]
      WorkflowRun.where(project: project, workflow_id: ids.compact).order(created_at: :desc, id: :desc)
    end

    def self.recent(project, shown)
      RecentRunResource.new(runs(project, shown).limit(RECENT_LIMIT), params: { live_workflow_id: shown.draft_of_id || shown.id }).to_h
    end

    def self.call(run:, shown:) = new(run, shown).call

    # Whether the run's launches used the current version of `workflow`, the one the run ran: nil when no launch recorded one (a run of
    # steps that start no agent session, or one that has not launched yet), where staleness is unknown. A draft has
    # its own version numbers, so a run is only ever compared with the workflow it ran.
    def self.ran_current_version(workflow, step_runs)
      numbers = step_runs.filter_map { |sr| sr.workflow_version&.number }
      numbers.include?(workflow.current_version_number) unless numbers.empty?
    end

    def initialize(run, shown)
      @run = run
      @shown = shown
    end

    def call
      step_runs = @run.step_runs.includes(:step, :workflow_version).sort_by(&:id)
      overlay = Overlay.new(
        run: @run, draft_test: @run.workflow_id != (@shown.draft_of_id || @shown.id), step_runs: step_runs,
        canvas_step_ids: step_runs.to_h { |sr| [ sr.id, canvas_step_id(sr) ] },
        reviewer_names: reviewer_names(step_runs),
        assets: assets(step_runs),
        cable_stream: InertiaCable::Streams::StreamName.signed_stream_name(@run),
        ran_current_version: self.class.ran_current_version(@run.workflow_id == @shown.id ? @shown : @run.workflow, step_runs)
      )
      RunOverlayResource.new(overlay).to_h
    end

    private

    def canvas_step_id(step_run)
      if @run.workflow_id == @shown.id
        step_run.step_id if shown_step_ids.include?(step_run.step_id)
      elsif @shown.draft?
        shown_by_origin[step_run.step_id]
      else
        origin = step_run.step.origin_step_id
        origin if shown_step_ids.include?(origin)
      end
    end

    def shown_step_ids
      @shown_step_ids ||= @shown.visible_steps.to_set(&:id)
    end

    def shown_by_origin
      @shown_by_origin ||= @shown.visible_steps.select(&:origin_step_id).to_h { |step| [ step.origin_step_id, step.id ] }
    end

    def assets(step_runs)
      assets = @run.workflow_run_assets.order(:id).to_a
      ActiveRecord::Associations::Preloader.new(records: assets, associations: :produced_by_step_run,
                                                available_records: step_runs).call
      assets
    end

    def reviewer_names(step_runs)
      named = step_runs.select { |sr| Approvals::Deciders.named?(sr) }
      return {} if named.empty?

      users = User.where(id: named.flat_map(&:reviewer_user_ids).uniq).index_by(&:id)
      named.to_h { |sr| [ sr.id, Approvals::Deciders.awaited_names(sr, users: users) ] }
    end
  end
end
