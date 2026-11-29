# frozen_string_literal: true

module PreloadAssertions
  PRELOADED_TABLES = %w[sub_steps step_resource_links].freeze

  # Preloads bind the step ids, so the ids are read from the bound values, not the SQL text.
  def assert_no_step_preload_for(step_id, &)
    queries = []
    seen = []
    callback = lambda do |*, payload|
      next unless PRELOADED_TABLES.any? { |table| payload[:sql].include?(%(FROM "#{table}" WHERE)) && payload[:sql].include?('"step_id"') }

      queries << payload[:sql]
      binds = payload[:type_casted_binds]
      seen.concat((binds.respond_to?(:call) ? binds.call : binds).flatten)
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &)
    assert_not_empty queries, "no sub-step or link preload ran, so the absence check proves nothing"
    assert_not_empty seen, "the preload queries carried no bound step ids, so the absence check proves nothing"
    assert_not_includes seen, step_id, "the preload read sub-steps or links of step #{step_id}"
  end
end

ActiveSupport::TestCase.include PreloadAssertions
