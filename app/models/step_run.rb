# frozen_string_literal: true

class StepRun < ApplicationRecord
  extend Enumerize

  belongs_to :workflow_run, counter_cache: true
  belongs_to :step
  belongs_to :terminal_session, optional: true
  belongs_to :workflow_version, class_name: "EntityVersion", optional: true

  has_many :sub_step_runs, dependent: :destroy
  has_many :child_runs, class_name: "WorkflowRun", foreign_key: :parent_step_run_id, inverse_of: :parent_step_run, dependent: :nullify
  has_many :action_calls, dependent: :destroy
  has_many :action_jobs, dependent: :destroy
  has_many :produced_workflow_run_assets, class_name: "WorkflowRunAsset", foreign_key: :produced_by_step_run_id,
                                         dependent: :nullify, inverse_of: :produced_by_step_run

  enumerize :state, in: %i[pending running waiting_input suspended completed failed skipped cancelled], default: :pending,
                    predicates: true, scope: true

  broadcasts_to :workflow_run, on: :update

  validates :branch_verdict, inclusion: { in: Step::BRANCHES }, allow_nil: true

  before_create :copy_budget_cap

  scope :ordered, -> { joins(:step).order("steps.position ASC") }

  # A step that has not ended: waiting to start, running, waiting for input, or
  # suspended with its session until someone restores it (Sessions::Suspension).
  UNFINISHED_STATES = %w[pending running waiting_input suspended].freeze
  scope :unfinished, -> { where(state: UNFINISHED_STATES) }
  # Completed or skipped: nothing left for the agent to do on it.
  scope :done, -> { where(state: %w[completed skipped]) }

  HISTORY_ERROR_LIMIT = 2_000

  # A retry is a new step run of the same step. It carries the tally — which
  # attempt it is and what the earlier ones failed with — so get_step_run can
  # tell an agent or a person more than "failed".
  #
  # `revision_of` is the approval step run whose reviewer asked for another
  # version. Any later attempt of an agent step keeps the latest instruction, so
  # an on_failure retry or a team handoff of a revision still gets the feedback.
  def self.next_attempt!(workflow_run:, step:, revision_of: nil)
    earlier = workflow_run.step_runs.where(step: step).order(:id).to_a
    snapshot = earlier.any? ? { approval_snapshot: earlier.last.approval_snapshot } : {}
    instruction = revision_of ? revision_of.revision_instruction : (earlier.last&.revision_instruction if step.runs_session?)
    workflow_run.step_runs.create!(step: step, state: :pending, retry_count: earlier.size,
                                   error_history: earlier.filter_map(&:history_entry),
                                   revision_of_step_run_id: revision_of&.id, revision_instruction: instruction, **snapshot)
  end

  # Whether a step run is an approval, and who it names, is read from the step when the step run
  # is made and never again: the live step can be edited while the run is going, and the workflow
  # opens the approval from the steps it took when the run started. A retry or a next version copies
  # its predecessor's, so it follows the same run, not today's edit.
  def self.approval_snapshot_for(step)
    return unless step&.kind_approval?

    step.kind_config.to_h.slice("reviewers", "notify")
  end

  before_create :snapshot_approval, unless: -> { @approval_snapshot_given }

  def approval_snapshot=(value)
    @approval_snapshot_given = true
    super
  end

  # Step runs made before the snapshot existed have none and fall back to the step.
  def approval? = !approval_snapshot.nil? || step&.kind_approval? || false

  def snapshot_approval
    self.approval_snapshot = self.class.approval_snapshot_for(step)
  end

  def history_entry
    return if error_message.blank?

    { "step_run_id" => id, "state" => state.to_s, "error_category" => error_category,
      "error" => error_message.truncate(HISTORY_ERROR_LIMIT), "at" => (completed_at || updated_at)&.iso8601 }.compact
  end

  # From the step's session leaving the admission queue to the step's end. The
  # step is marked running before its session is even created, so its own
  # started_at includes the wait for a slot.
  def execution_seconds
    started = terminal_session&.started_at
    return unless started && completed_at

    seconds = (completed_at - started).round
    seconds unless seconds.negative?
  end

  def mark_running!
    update!(state: :running, started_at: Time.current, error_message: nil)
  end

  def mark_waiting!
    update!(state: :waiting_input)
  end

  def mark_awaiting_approval!
    update!(state: :waiting_input, started_at: started_at || Time.current)
  end

  def mark_suspended!
    update!(state: :suspended)
  end

  # The sessions this step ran in, newest first: its current one and the suspended
  # ones each Restore continued (TerminalSession#restored_from_session).
  def session_history
    sessions = []
    session = terminal_session
    while session && sessions.size < 50
      sessions << session
      session = session.restored_from_session
    end
    sessions
  end

  def mark_completed!
    update!(state: :completed, completed_at: Time.current)
  end

  def mark_failed!(message = nil, error_category: nil)
    update!(state: :failed, completed_at: Time.current, error_message: message,
            error_category: error_category&.to_s)
  end

  def mark_skipped!(reason = nil)
    update!(state: :skipped, completed_at: Time.current, skip_reason: reason)
  end

  # `reason` is what the session died of, when something diagnosed it — a spend
  # limit, a lost node. A cancelled step with an empty error_message reads as "someone
  # clicked cancel", which is exactly the wrong thing to tell a user whose account is
  # out of credit.
  def mark_cancelled!(reason = nil)
    update!(state: :cancelled, completed_at: Time.current,
            error_message: reason.presence || error_message)
  end

  def create_sub_step_runs!
    step.sub_steps.active.each do |sub_step|
      sub_step_runs.find_or_create_by!(sub_step: sub_step) do |ssr|
        ssr.state = :pending
      end
    end
  end

  def retryable?
    failed?
  end

  def retry_count
    self[:retry_count].to_i
  end

  private

  # The cap in force when the attempt is created; editing the step later must not move it.
  def copy_budget_cap
    self.budget_cents = step.budget_cents
  end
end
