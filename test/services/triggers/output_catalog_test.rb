# frozen_string_literal: true

require "test_helper"

class Triggers::OutputCatalogTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @project = create(:project, owner: @user, company: @user.companies.first)
    @workflow = create(:workflow, scope: @project)
  end

  def bind(event_type, **attributes)
    create(:trigger_binding, project: @project, workflow: @workflow, created_by: @user, event_type: event_type, **attributes)
  end

  test "a workflow without triggers provides nothing" do
    assert_empty Triggers::OutputCatalog.for_workflow(@workflow)
    assert_empty Triggers::OutputCatalog.keys_for(@workflow)
  end

  test "a schedule trigger provides fired_at and the period keys, typed" do
    bind("schedule.fired", schedule_config: { "cron" => "0 9 * * 1" })
    outputs = Triggers::OutputCatalog.for_workflow(@workflow).index_by(&:key)

    assert_equal %w[fired_at period.day period.week_start period.week_end period.last_week_start period.last_week_end
                    period.month_start period.month_end period.last_month_start period.last_month_end
                    period.prior_month_start period.prior_month_end].sort, outputs.keys.sort
    assert_equal "aixle/datetime@1", outputs["fired_at"].type
    assert_equal "When the schedule fired", outputs["fired_at"].label
    assert_equal "aixle/date@1", outputs["period.week_start"].type
    assert_equal %w[manual schedule], outputs["period.week_start"].triggers
  end

  test "the union of a schedule and a webhook trigger marks each output with its trigger kinds" do
    bind("schedule.fired", schedule_config: { "cron" => "0 9 * * 1" })
    bind("webhook.received")
    outputs = Triggers::OutputCatalog.for_workflow(@workflow).index_by(&:key)

    assert_equal [ "webhook" ], outputs["webhook.payload"].triggers
    assert_equal "aixle/record@1", outputs["webhook.payload"].type
    assert_equal %w[manual schedule], outputs["fired_at"].triggers
    assert_equal "aixle/date@1", Triggers::OutputCatalog.type_of("period.week_start")
    assert_includes Triggers::OutputCatalog.keys_for(@workflow), "webhook.payload"
  end

  test "a key under webhook.payload is untyped and an unknown key has no type" do
    assert_nil Triggers::OutputCatalog.type_of("webhook.payload.customer.id")
    assert_nil Triggers::OutputCatalog.type_of("nope")
    assert_equal "aixle/record@1", Triggers::OutputCatalog.type_of("webhook.payload")
  end

  test "only enabled triggers provide outputs" do
    bind("webhook.received", enabled: false)

    assert_empty Triggers::OutputCatalog.for_workflow(@workflow)
  end

  test "a disabled single schedule still lists the period for manual runs" do
    bind("schedule.fired", schedule_config: { "cron" => "0 9 * * 1" }, enabled: false)
    outputs = Triggers::OutputCatalog.for_workflow(@workflow).index_by(&:key)

    assert_includes outputs.keys, "period.prior_month_start"
    assert_equal [ [ "manual" ] ], outputs.values.map(&:triggers).uniq
  end

  test "an enabled schedule lists schedule and manual" do
    bind("schedule.fired", schedule_config: { "cron" => "0 9 * * 1" })

    assert_equal [ %w[manual schedule] ], Triggers::OutputCatalog.for_workflow(@workflow).map(&:triggers).uniq
  end

  test "the Start node lists the period for manual runs exactly when a manual run gets one" do
    assert_equal [], Triggers::OutputCatalog.for_workflow(@workflow).select { |o| o.triggers.include?("manual") }
    assert_equal({}, Schedules::RunContext.manual(@workflow))

    bind("schedule.fired", schedule_config: { "cron" => "0 9 * * 1" }, enabled: false)
    @workflow.reload
    assert_predicate Schedules::RunContext.manual(@workflow), :any?
    assert_includes Triggers::OutputCatalog.keys_for(@workflow), "period.day"

    bind("schedule.fired", schedule_config: { "cron" => "0 9 * * 2" })
    @workflow.reload
    assert_equal({}, Schedules::RunContext.manual(@workflow))
    assert_not(Triggers::OutputCatalog.for_workflow(@workflow).any? { |o| o.triggers.include?("manual") })
  end

  test "two schedules list the period for the schedule only" do
    2.times { |n| bind("schedule.fired", schedule_config: { "cron" => "0 9 * * #{n + 1}" }) }

    assert_equal [ [ "schedule" ] ], Triggers::OutputCatalog.for_workflow(@workflow).map(&:triggers).uniq
  end

  test "a draft provides what its live workflow's triggers provide" do
    bind("schedule.fired", schedule_config: { "cron" => "0 9 * * 1" })
    draft = WorkflowDrafts.open!(@workflow, actor: Versions::Actor.ui(@user))

    assert_includes Triggers::OutputCatalog.keys_for(draft), "period.week_start"
    assert_equal Triggers::OutputCatalog.keys_for(@workflow), Triggers::OutputCatalog.keys_for(draft)
  end

  test "a declared record input is listed as a record on the Start node" do
    @workflow.update!(config: { "inputs" => [ { "name" => "customer", "label" => "Customer", "type" => "aixle/record@1", "required" => false } ] })
    output = Triggers::OutputCatalog.for_workflow(@workflow).find { |row| row.key == "input.customer" }

    assert_equal "aixle/record@1", output.type
    assert_equal "Customer", output.label
  end

  test "check options type every start key whatever triggers the workflow has" do
    types = Triggers::OutputCatalog.check_options(@workflow)[:context_types]

    assert_equal "aixle/date@1", types["period.week_start"]
    assert_equal "aixle/datetime@1", types["fired_at"]
    assert_equal "aixle/record@1", types["webhook.payload"]
    assert_empty Triggers::OutputCatalog.check_options(@workflow)[:context_keys]
  end
end
