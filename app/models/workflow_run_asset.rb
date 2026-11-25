# frozen_string_literal: true

class WorkflowRunAsset < ApplicationRecord
  include WorkflowRunAssetUploader::Attachment(:file)
  include PubliclyShareable

  belongs_to :workflow_run
  belongs_to :produced_by_step_run, class_name: "StepRun", optional: true, inverse_of: :produced_workflow_run_assets

  belongs_to :edited_by, class_name: "User", optional: true
  belongs_to :supersedes, class_name: "WorkflowRunAsset", optional: true, inverse_of: :superseded_by

  has_many :superseded_by, class_name: "WorkflowRunAsset", foreign_key: :supersedes_id,
    inverse_of: :supersedes, dependent: :nullify

  validates :name, presence: true
  validate :name_shape

  scope :by_step_run, ->(step_run_id) { where(produced_by_step_run_id: step_run_id) }
  scope :publicly_shared, -> { where.not(public_token: nil) }

  # The newest row of each name in a run: an edit is a new row, never an overwrite.
  scope :latest_per_name, lambda {
    where("workflow_run_assets.id IN (SELECT MAX(id) FROM workflow_run_assets GROUP BY workflow_run_id, name)")
  }

  def superseded? = superseded_by.exists?

  def shared_file = file
  def shared_content_type = content_type.presence || file&.mime_type

  private

  def name_shape
    return if name.blank? || SafeRelativePath.valid?(name)

    errors.add(:name, Asset::NAME_MESSAGE)
  end
end
