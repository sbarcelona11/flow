# frozen_string_literal: true

module Workflows
  # What a For each's run page lists for review: one entry per item whose child run waits on an approval, with a preview of
  # the outputs that approval waits on. Items come only from the For each step run's own children (LoopItems.runs), never from
  # an id the request names, so a listing can't reach another run's approval.
  module ApprovalReview
    MAX_ENTRIES = 100
    MAX_OUTPUTS = 5
    EXCERPT_CHARS = 2000
    MAX_TEXT_BYTES = 200.kilobytes
    TEXT_EXTENSIONS = %w[.md .txt .json .csv].freeze

    module_function

    # `asset_url` turns a child run and one of its files into the link of the file.
    def of(step_run, user:, asset_url:)
      pairs = entries(step_run)
      return [] if pairs.empty?

      project = step_run.workflow_run.project
      items = step_run.loop_items.index_by { |entry| entry["index"] }
      outputs = outputs_by_approval(pairs.map(&:last))
      deciders = {}
      pairs.map do |index, approval|
        child = approval.workflow_run
        decision = decider_verdict(deciders, approval, user)
        assets = outputs.fetch(approval.id)
        { index: index, key: items.dig(index, "key").to_s.truncate(LoopSummary::KEY_MAX), child_run_id: child.id,
          child_run_path: Rails.application.routes.url_helpers.company_project_workflow_run_path(project, child, company_slug: project.company.slug),
          approval_step_run_id: approval.id, step_name: approval.step.name,
          can_decide: decision[:can_decide], refusal: decision[:refusal], token: digest(approval, assets),
          preview: preview(child, assets, asset_url) }
      end
    end

    # [index, approval step run] for each item whose child run waits on an approval nobody has decided yet, by item index.
    # An item whose body holds two such approvals at once is listed by the earlier one.
    def entries(step_run)
      return [] unless step_run.loop_items.is_a?(Array)

      project_id = step_run.workflow_run.project_id
      runs = LoopItems.runs(step_run).select { |_index, run| run.project_id == project_id }.sort_by(&:first)
      return [] if runs.empty?

      ActiveRecord::Associations::Preloader.new(records: runs.map(&:last), associations: { step_runs: :step }).call
      runs.filter_map do |index, run|
        approval = run.step_runs.select { |candidate| open?(candidate) }.min_by(&:id)
        [ index, approval ] if approval
      end.first(MAX_ENTRIES)
    end

    # Changes when the approval is touched, when an output it waits on is replaced by a newer file of the same name, when a
    # new name appears and when a file is edited: what a person who looked at the preview can no longer rely on.
    def token(approval)
      digest(approval, newest_per_name(waited_on_assets(approval)))
    end

    def open?(step_run) = step_run.waiting_input? && step_run.decision.nil? && step_run.approval?

    def digest(approval, assets)
      parts = assets.map { |asset| [ asset.id, asset.updated_at.utc.iso8601(6) ] }.sort
      Digest::SHA256.hexdigest([ approval.id, approval.updated_at.utc.iso8601(6), parts ].to_json)
    end

    # The outputs an approval waits on: the newest file of each name written by the steps it depends on, as
    # WorkflowService#newest_output? defines them.
    def waited_on_assets(approval)
      run = approval.workflow_run
      producer_ids = run.step_runs.where(step_id: approval.step.depends_on_step_ids).ids
      run.workflow_run_assets.where(produced_by_step_run_id: producer_ids).to_a
    end

    def newest_per_name(assets) = assets.group_by(&:name).values.map { |rows| rows.max_by(&:id) }

    # One query for the files of every listed child, whatever the number of items.
    def outputs_by_approval(approvals)
      producers = approvals.to_h do |approval|
        depends = approval.step.depends_on_step_ids
        [ approval.id, approval.workflow_run.step_runs.select { |sr| depends.include?(sr.step_id) }.map(&:id) ]
      end
      files = WorkflowRunAsset.where(workflow_run_id: approvals.map(&:workflow_run_id), produced_by_step_run_id: producers.values.flatten)
                              .group_by(&:workflow_run_id)
      approvals.to_h do |approval|
        own = files.fetch(approval.workflow_run_id, []).select { |asset| producers.fetch(approval.id).include?(asset.produced_by_step_run_id) }
        [ approval.id, newest_per_name(own) ]
      end
    end

    # Who may decide is the same for every approval with the same reviewers on runs of the same starter, so the checks that
    # read memberships and users run once per kind of approval, not once per item.
    def decider_verdict(cache, approval, user)
      key = [ approval.reviewer_user_ids, Approvals::Deciders.named_by_step?(approval), approval.workflow_run.user_id ]
      cache[key] ||= begin
        can = Approvals::Deciders.may_decide?(approval, user)
        { can_decide: can, refusal: can ? nil : Approvals::Deciders.refusal(approval) }
      end
    end

    def preview(child, assets, asset_url)
      assets.sort_by(&:name).first(MAX_OUTPUTS).map do |asset|
        kind = kind_of(asset)
        { name: asset.name, kind: kind, excerpt: kind == "text" ? excerpt(asset) : nil,
          image_url: kind == "image" ? asset_url.call(child, asset) : nil }
      end
    end

    def kind_of(asset)
      type = asset.content_type.to_s
      return "image" if type.start_with?("image/")

      text = type.start_with?("text/") || type == "application/json" || TEXT_EXTENSIONS.include?(File.extname(asset.name).downcase)
      text ? "text" : "file"
    end

    def excerpt(asset)
      return unless asset.file && asset.file.size.to_i <= MAX_TEXT_BYTES

      text = asset.file.open { |io| io.read }.to_s.force_encoding(Encoding::UTF_8)
      text.valid_encoding? ? text.first(EXCERPT_CHARS) : nil
    rescue Shrine::FileNotFound
      nil
    end

    private_class_method :digest, :waited_on_assets, :newest_per_name, :outputs_by_approval, :decider_verdict, :preview, :kind_of, :excerpt
  end
end
