# frozen_string_literal: true

module Workflows
  # What a Run a workflow step hands back to its own run: the files the step's `collect` list names, as files of the
  # parent run produced by the step. The bytes are copied by the storage (an S3 object copy, never read into the app),
  # because a stored object is deleted with the asset that points at it and a shared one would lose its bytes with
  # whichever run is deleted first.
  #
  # Safe to run again: every source is found before anything is copied, a name the step already holds is skipped, and a
  # copy that fails takes the objects it stored with it.
  #
  # A For each step instead writes `<output_name>/items.json`, the list of its items with what became of each, and one
  # `<output_name>/<collect name>.json` per collect entry, the values of the items that completed. A file is referenced
  # (`{ asset_id, name, run_id }`) from the child run that holds it, never copied: it stays with that run.
  module CollectedOutput
    Missing = Class.new(StandardError)
    TooLarge = Class.new(StandardError)

    ITEMS_NAME = "items"
    ITEMS_FILE = "#{ITEMS_NAME}.json"
    LIST_SUFFIX = ".json"
    INLINE_MAX_BYTES = 4.kilobytes
    TEXT_TYPES = %w[application/json application/xml].freeze

    module_function

    # The files a run_workflow step declares as its outputs, as the names under its output folder.
    def declared_names(config)
      config = config.to_h
      folder = config["output_name"].presence || Step::RUN_WORKFLOW_DEFAULT_OUTPUT_NAME
      names = Array(config["collect"]).filter_map { |entry| entry["output_name"] if entry.is_a?(Hash) && entry["output_name"].is_a?(String) }
      return names.map { |name| "#{folder}/#{name}" } unless ForEach.present?(config)

      [ "#{folder}/#{ITEMS_FILE}" ] + names.map { |name| "#{folder}/#{name}#{LIST_SUFFIX}" }
    end

    # The type of one declared output of a For each step: the item list holds records, each collected list holds files.
    def list_type(file)
      File.basename(file.to_s) == ITEMS_FILE ? "list<#{Modules::PortTypes::RECORD}>" : "list<#{Modules::PortTypes::FILE}>"
    end

    # items.json and the collected lists, written once from the step run's snapshot and the runs of its items. Nothing is
    # written when one of them is over `max_bytes`; a name the step already holds is left as it is.
    def items!(step_run, max_bytes: Step::ACTION_OUTPUT_MAX_BYTES)
      config = step_run.step.kind_config.to_h
      folder = config["output_name"]
      rows = item_rows(step_run, Array(config["collect"]))
      files = { "#{folder}/#{ITEMS_FILE}" => rows.map { |row| row.except(:values) } }
      Array(config["collect"]).each do |entry|
        name = entry["output_name"]
        files["#{folder}/#{name}#{LIST_SUFFIX}"] = rows.filter_map { |row| row[:values][name] if row[:status] == "completed" && row[:values].key?(name) }
      end
      encoded = files.transform_values { |payload| JSON.generate(payload) }
      raise TooLarge, "The collected output is larger than #{ActiveSupport::NumberHelper.number_to_human_size(max_bytes)}." if encoded.values.any? { |text| text.bytesize > max_bytes }

      write_all!(step_run, encoded)
    end

    def single!(step_run, child_run)
      config = step_run.step.kind_config.to_h
      sources = Array(config["collect"]).map do |entry|
        source = source_asset(child_run, entry)
        raise Missing, "#{child_run.workflow.name} finished without #{entry['output_name']}." unless source&.file

        [ "#{config['output_name']}/#{entry['output_name']}", source ]
      end
      copy_all!(step_run, sources)
    end

    # The cleanup sits inside the transaction block: it runs only for a failure that rolls the copies back. A failure of
    # the COMMIT itself has an unknown outcome, and deleting the objects then would leave committed assets without bytes.
    # The step run row lock makes an overlapping attempt wait, then find the names this one committed.
    def copy_all!(step_run, sources)
      WorkflowRunAsset.transaction do
        StepRun.where(id: step_run.id).lock.pick(:id)
        stored = []
        begin
          sources.each do |name, source|
            next if step_run.workflow_run.workflow_run_assets.exists?(name: name, produced_by_step_run_id: step_run.id)

            copy!(step_run, source, name, stored)
          end
        rescue StandardError
          stored.each { |file| file.delete rescue nil }
          raise
        end
      end
    end

    def item_rows(step_run, collect)
      runs = LoopItems.runs(step_run)
      step_run.loop_items.map do |entry|
        run = runs[entry["index"]]
        status = item_status(entry, run)
        values = status == "completed" ? values_of(run, collect) : {}
        { index: entry["index"], key: entry["key"], item: entry["value"], status: status, run_id: run&.id, outputs: values, values: values }
      end
    end

    def item_status(entry, run)
      return (entry["not_started"] || entry["stop"] == "budget" ? "not_started" : "failed") unless run
      return "completed" if run.completed?
      return "not_started" if entry["not_started"] || run.pending?
      return "failed" if run.failed?

      "cancelled"
    end

    def values_of(run, collect)
      collect.each_with_object({}) do |spec, values|
        asset = source_asset(run, spec)
        next unless asset&.file

        values[spec["output_name"]] = inline(asset) || { "asset_id" => asset.id, "name" => asset.name, "run_id" => run.id }
      end
    end

    def inline(asset)
      return nil unless asset.file_size.to_i <= INLINE_MAX_BYTES && text?(asset)

      text = asset.file.open { |io| io.read(INLINE_MAX_BYTES + 1) }.to_s.force_encoding(Encoding::UTF_8)
      return nil if text.bytesize > INLINE_MAX_BYTES || !text.valid_encoding?

      asset.name.end_with?(LIST_SUFFIX) ? (JSON.parse(text) rescue text) : text
    end

    def text?(asset)
      type = asset.content_type.to_s
      type.start_with?("text/") || TEXT_TYPES.include?(type) || (type.blank? && Modules::PortTypes::TEXT_EXTENSIONS.include?(File.extname(asset.name).downcase))
    end

    def write_all!(step_run, encoded)
      WorkflowRunAsset.transaction do
        StepRun.where(id: step_run.id).lock.pick(:id)
        stored = []
        begin
          encoded.each do |name, text|
            next if step_run.workflow_run.workflow_run_assets.exists?(name: name, produced_by_step_run_id: step_run.id)

            stored << Actions::OutputWriter.write!(step_run: step_run, name: name, payload: text).file
          end
        rescue StandardError
          stored.each { |file| file.delete rescue nil }
          raise
        end
      end
    end

    def source_asset(child_run, entry)
      step_run_ids = child_run.step_runs.where(step_id: entry["step_key"].to_i, state: "completed").pluck(:id)
      child_run.workflow_run_assets.where(produced_by_step_run_id: step_run_ids, name: entry["output_name"]).order(:id).last
    end

    def copy!(step_run, source, name, stored)
      asset = step_run.workflow_run.workflow_run_assets.new(
        name: name, produced_by_step_run: step_run, content_type: source.content_type, file_size: source.file_size, provenance: source.provenance
      )
      asset.file_attacher.attach(source.file)
      stored << asset.file
      asset.s3_key = asset.file.id
      asset.save!
    end

    private_class_method :copy_all!, :source_asset, :copy!, :item_rows, :item_status, :values_of, :inline, :text?, :write_all!
  end
end
