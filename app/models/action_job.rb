# frozen_string_literal: true

class ActionJob < ApplicationRecord
  STATES = %w[queued processing completed failed timed_out].freeze
  OPEN_STATES = %w[queued processing].freeze
  POLL_ERROR_LIMIT = 5
  # How long a synchronous call waits for a free slot of a rate-limited connector; an asynchronous one waits as long as
  # its own deadline.
  QUEUED_SYNC_DEADLINE_SECONDS = 3_600
  # The workflow polls at most every 900 s after the first 16 minutes, so it can notice the deadline 900 s late, and
  # then the fetch needs up to 600 s: 2 * 900 + 600.
  WORKFLOW_MARGIN_SECONDS = 2_400

  belongs_to :step_run
  belongs_to :project
  belongs_to :action_call, optional: true
  belongs_to :workflow_run_asset, optional: true

  validates :state, inclusion: { in: STATES }
  validates :target_type, :deadline_at, presence: true

  before_validation :take_tenant_from_step_run, on: :create

  scope :open_jobs, -> { where(state: OPEN_STATES) }

  def open? = OPEN_STATES.include?(state)

  def port_handle
    { "project_id" => project_id, "kind_config" => kind_config, "handle" => handle }
  end

  def workflow_deadline_seconds
    (deadline_at - created_at).ceil + WORKFLOW_MARGIN_SECONDS
  end

  def fail!(message, unknown: false)
    close!("failed", error: message, outcome_unknown: unknown)
  end

  # Closes a job only while it is still queued, so a step that ended while it waited cannot close a job that a poll
  # sent in the meantime. Returns whether this call closed it.
  def cancel_unsent!(message)
    closed = self.class.where(id: id, state: "queued")
                 .update_all(state: "failed", error: message, outcome_unknown: false, updated_at: Time.current)
    reload
    closed == 1
  end

  def time_out!(message)
    close!("timed_out", error: message)
  end

  def complete!(result: nil, asset: nil)
    close!("completed", result: result, workflow_run_asset_id: asset&.id)
  end

  private

  # Closes only a job that is still open, in one statement, so a late poll can't reopen or overwrite a closed one.
  def close!(new_state, **attributes)
    self.class.where(id: id, state: OPEN_STATES).update_all(attributes.merge(state: new_state, updated_at: Time.current))
    reload
  end

  def take_tenant_from_step_run
    project = step_run&.workflow_run&.project
    return unless project

    self.project = project
    self.company_id = project.company_id
  end
end
