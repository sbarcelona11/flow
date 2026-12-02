# frozen_string_literal: true

module Workflows
  # The items a For each step repeats over, fixed on the step run the first time the loop starts: later attempts, retries and
  # re-delivered activities read this snapshot, never the list again, so an item can't appear or change between them.
  # A refusal names what is wrong with the list, never an item's value. The snapshot is the only place the values live;
  # nothing that goes into Temporal history carries them.
  module LoopItems
    Refused = Class.new(StandardError)

    MAX_LIST_BYTES = 1.megabyte
    MAX_ITEM_BYTES = 4.kilobytes
    LIST_NESTING = 20
    MAX_KEY_LENGTH = 200
    MAX_RETRY_CHAIN = 10

    module_function

    # [ { "index", "key", "value", "run_id", "reused_from", "body_fingerprint", "error" } ], stored on the step run. The markers
    # `stop` (fail_fast | budget) and `not_started` are added when a loop is stopped.
    #
    # A later attempt of the same step in the same run carries the earlier attempt's items over instead of reading the list
    # again. A run that retries another run reads the list and takes over the items of the retried run's step. In both, an
    # item whose run completed is kept (`run_id`, `reused_from`) and not run again; `body_fingerprint` is the digest of what the body does (BodyFingerprint) when the child was created.
    def snapshot!(step_run, body_fingerprint: nil)
      return step_run.loop_items if step_run.loop_items.is_a?(Array)

      step_run.with_lock do
        next step_run.loop_items if step_run.loop_items.is_a?(Array)

        built = build(step_run, body_fingerprint)
        step_run.update_columns(loop_items: built)
        built
      end
    end

    # Records what became of the items (their run, the body version they ran, why one was refused or not started) in one
    # write. `changes` maps an item's index to the fields to set; the other items are left as they are.
    # With a block, the changes are worked out from the items as they are once the row is locked, so two writers can't each
    # decide from a stale copy.
    def record!(step_run, changes = nil)
      return if changes && changes.empty?

      step_run.with_lock do
        items = step_run.loop_items.map(&:dup)
        (changes || yield(items)).each { |index, fields| items.fetch(index).merge!(fields) }
        step_run.update_columns(loop_items: items)
      end
    end

    # What became of one item: completed, failed, cancelled, not_started (never started, or its run is still pending) or
    # running. Shared by the run page and the collected outputs, so the two can't disagree about an item.
    def status(entry, run)
      return (entry["not_started"] || entry["stop"] == "budget" ? "not_started" : "failed") unless run
      return "completed" if run.completed?
      return "not_started" if entry["not_started"] || run.pending?
      return "failed" if run.failed?
      return "cancelled" if run.cancelled?

      "running"
    end

    # The run of each item, by index: the child this step run started, else the one it kept from an earlier attempt or run.
    def runs(step_run)
      own = step_run.child_runs.index_by(&:item_index)
      kept = WorkflowRun.where(id: step_run.loop_items.to_a.filter_map { |entry| entry["run_id"] }).index_by(&:id)
      step_run.loop_items.to_a.to_h { |entry| [ entry["index"], own[entry["index"]] || kept[entry["run_id"]] ] }.compact
    end

    def build(step_run, body_fingerprint)
      attempts = earlier_attempts(step_run)
      if attempts.any?
        items = attempts.first.loop_items.map { |entry| fresh(entry["index"], entry["key"], entry["value"]) }
        return LoopReuse.apply(step_run, items, attempts, by: :index)
      end

      items = fresh_items(step_run)
      chain = retry_chain(step_run)
      return items if chain.empty? || !body_fingerprint

      by = step_run.step.kind_config.dig("for_each", "item_key") ? :key : :value
      LoopReuse.apply(step_run, items, chain, by: by, body_fingerprint: body_fingerprint)
    end

    def earlier_attempts(step_run)
      step_run.workflow_run.step_runs.where(step_id: step_run.step_id).where("step_runs.id < ?", step_run.id)
              .where.not(loop_items: nil).order(id: :desc).to_a
    end

    # The attempts of this step in every run this one retries, nearest run first, however many retries back: a retry that
    # failed before the loop has none, and the items finished before it are still to be kept. A chain longer than
    # MAX_RETRY_CHAIN is refused, because what it did can no longer be seen.
    def retry_chain(step_run)
      run = step_run.workflow_run
      found = []
      MAX_RETRY_CHAIN.times do
        run = run.retried_from_run
        return found unless run

        found.concat(run.step_runs.where(step_id: step_run.step_id).where.not(loop_items: nil).order(id: :desc).to_a)
      end
      raise Refused, "This run retries more than #{MAX_RETRY_CHAIN} runs back, so its finished items can't be found. Start a new run instead." if run.retried_from_run

      found
    end

    def fresh_items(step_run)
      config = step_run.step.kind_config
      list = read_list(step_run.workflow_run, config.dig("for_each", "items"))
      raise Refused, "The list to repeat over isn't a JSON array." unless list.is_a?(Array)

      max = ForEach.max_items(config)
      raise Refused, "The list has #{list.size} items, more than this For each's limit of #{max}. Nothing was started." if list.size > max

      items = list.each_with_index.map { |value, index| entry(config, value, index) }
      assert_unique_keys!(items)
      items
    end

    def fresh(index, key, value)
      { "index" => index, "key" => key, "value" => value, "run_id" => nil, "reused_from" => nil, "body_fingerprint" => nil, "error" => nil }
    end

    def entry(config, value, index)
      raise Refused, "Item #{index + 1} is larger than 4 KB." if value.to_json.bytesize > MAX_ITEM_BYTES

      fresh(index, key_of(config.dig("for_each", "item_key"), value, index), value)
    end

    def key_of(expression, value, index)
      return index.to_s unless expression

      outcome = Transforms::Evaluator.call(expression: expression, inputs: value, format: "json")
      key = outcome.value
      raise Refused, "The key of item #{index + 1} isn't text or a number." if outcome.error || !(key.is_a?(String) || key.is_a?(Numeric)) || key == ""
      raise Refused, "The key of item #{index + 1} isn't text or a number." if key.is_a?(Float) && !key.finite?

      raise Refused, "The key of item #{index + 1} is longer than #{MAX_KEY_LENGTH} characters." if key.to_s.length > MAX_KEY_LENGTH

      key.to_s
    end

    def assert_unique_keys!(items)
      first_seen = {}
      items.each do |item|
        earlier = first_seen[item["key"]]
        raise Refused, "Items #{earlier + 1} and #{item['index'] + 1} have the same key; keys must be unique." if earlier

        first_seen[item["key"]] = item["index"]
      end
    end

    # A context key's value, or the text of a file an earlier step of this run wrote. Anything else is for the caller to refuse.
    def read_list(run, binding)
      binding = binding.to_h
      if binding.key?("context")
        value, unreadable = ForEach.context_value(run.shared_context.to_h, binding["context"])
        raise Refused, "The list to repeat over isn't a JSON array." if unreadable

        raise Refused, "The list is larger than 1 MB." if value.to_json.bytesize > MAX_LIST_BYTES

        value
      elsif binding["output"].is_a?(Hash)
        parse(file_text(run, binding["output"]))
      end
    end

    def file_text(run, output)
      ref = InstructionReferences::Ref.new(type: "output", id: output["step"].to_s, name: output["file"].to_s, text: "")
      asset, reason = Actions::OutputInputs.find_asset(run, ref)
      raise Refused, "The list to repeat over is not available: #{reason}." unless asset
      raise Refused, "The list is larger than 1 MB." if asset.file_size.to_i > MAX_LIST_BYTES
      raise Refused, "The list to repeat over is not available: the file has no content." unless asset.file

      text = asset.file.open { |io| io.read(MAX_LIST_BYTES + 1) }.to_s
      raise Refused, "The list is larger than 1 MB." if text.bytesize > MAX_LIST_BYTES

      text.force_encoding(Encoding::UTF_8)
    end

    def parse(text)
      return nil unless text.valid_encoding?

      JSON.parse(text, max_nesting: LIST_NESTING, allow_duplicate_key: false)
    rescue JSON::ParserError, EncodingError
      nil
    end

    private_class_method :build, :earlier_attempts, :retry_chain, :fresh_items, :fresh, :entry, :key_of, :assert_unique_keys!, :read_list, :file_text, :parse
  end
end
