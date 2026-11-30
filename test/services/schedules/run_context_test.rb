# frozen_string_literal: true

require "test_helper"

class Schedules::RunContextTest < ActiveSupport::TestCase
  PERIOD_KEYS = %w[day week_start week_end last_week_start last_week_end month_start month_end last_month_start last_month_end prior_month_start prior_month_end].freeze

  setup do
    @binding = build(:trigger_binding, event_type: TriggerBinding::SCHEDULE_EVENT_TYPE)
  end

  def context(fired_at, zone, created_at: nil)
    @binding.schedule_config = { "cron" => "0 9 * * 1", "timezone" => zone }
    event = build(:trigger_event, event_type: TriggerBinding::SCHEDULE_EVENT_TYPE, data: { "fired_at" => fired_at }.compact)
    event.created_at = created_at if created_at
    Schedules::RunContext.call(event, @binding)
  end

  def period(fired_at, zone) = context(fired_at, zone)["period"].values_at(*PERIOD_KEYS)

  test "dst switch in Madrid gives the local Monday" do
    ctx = context("2026-03-29T22:30:00Z", "Europe/Madrid")

    assert_equal "2026-03-30T00:30:00+02:00", ctx["fired_at"]
    assert_equal({ "day" => "2026-03-30", "week_start" => "2026-03-30", "week_end" => "2026-04-05",
                   "last_week_start" => "2026-03-23", "last_week_end" => "2026-03-29",
                   "month_start" => "2026-03-01", "month_end" => "2026-03-31",
                   "last_month_start" => "2026-02-01", "last_month_end" => "2026-02-28",
                   "prior_month_start" => "2026-01-01", "prior_month_end" => "2026-01-31" }, ctx["period"])
  end

  test "fall-back night in Madrid keeps the local Monday" do
    ctx = context("2026-10-25T23:30:00Z", "Europe/Madrid")

    assert_equal "2026-10-26T00:30:00+01:00", ctx["fired_at"]
    assert_equal %w[2026-10-26 2026-10-26 2026-11-01 2026-10-19 2026-10-25 2026-10-01 2026-10-31 2026-09-01 2026-09-30 2026-08-01 2026-08-31],
                 ctx["period"].values_at(*PERIOD_KEYS)
  end

  test "São Paulo, behind UTC, is still on Sunday when UTC is on Monday" do
    ctx = context("2026-11-02T02:30:00Z", "America/Sao_Paulo")

    assert_equal "2026-11-01T23:30:00-03:00", ctx["fired_at"]
    assert_equal %w[2026-11-01 2026-10-26 2026-11-01 2026-10-19 2026-10-25 2026-11-01 2026-11-30 2026-10-01 2026-10-31 2026-09-01 2026-09-30],
                 ctx["period"].values_at(*PERIOD_KEYS)
  end

  test "00:30 on the first of a month, in a zone behind UTC and in one ahead of it" do
    assert_equal %w[2026-12-01 2026-11-30 2026-12-06 2026-11-23 2026-11-29 2026-12-01 2026-12-31 2026-11-01 2026-11-30 2026-10-01 2026-10-31],
                 period("2026-12-01T03:30:00Z", "America/Sao_Paulo")
    assert_equal %w[2026-12-01 2026-11-30 2026-12-06 2026-11-23 2026-11-29 2026-12-01 2026-12-31 2026-11-01 2026-11-30 2026-10-01 2026-10-31],
                 period("2026-11-30T11:30:00Z", "Pacific/Auckland")
  end

  test "month boundary in Madrid is the next local day" do
    assert_equal %w[2026-11-01 2026-10-26 2026-11-01 2026-10-19 2026-10-25 2026-11-01 2026-11-30 2026-10-01 2026-10-31 2026-09-01 2026-09-30],
                 period("2026-10-31T23:30:00Z", "Europe/Madrid")
  end

  test "a zone behind UTC stays in the old year" do
    assert_equal %w[2026-12-31 2026-12-28 2027-01-03 2026-12-21 2026-12-27 2026-12-01 2026-12-31 2026-11-01 2026-11-30 2026-10-01 2026-10-31],
                 period("2027-01-01T03:00:00Z", "America/New_York")
  end

  test "the first of January in ISO week 53 belongs to the week that started in December" do
    assert_equal %w[2027-01-01 2026-12-28 2027-01-03 2026-12-21 2026-12-27 2027-01-01 2027-01-31 2026-12-01 2026-12-31 2026-11-01 2026-11-30],
                 period("2027-01-01T09:00:00Z", "UTC")
  end

  test "a January fire has the previous December as last month" do
    assert_equal %w[2026-01-15 2026-01-12 2026-01-18 2026-01-05 2026-01-11 2026-01-01 2026-01-31 2025-12-01 2025-12-31 2025-11-01 2025-11-30],
                 period("2026-01-15T09:00:00Z", "UTC")
  end

  test "leap year February has 29 days, and March looks back to it" do
    assert_equal %w[2028-02-29 2028-02-28 2028-03-05 2028-02-21 2028-02-27 2028-02-01 2028-02-29 2028-01-01 2028-01-31 2027-12-01 2027-12-31],
                 period("2028-02-29T09:00:00Z", "UTC")
    assert_equal %w[2028-03-01 2028-02-28 2028-03-05 2028-02-21 2028-02-27 2028-03-01 2028-03-31 2028-02-01 2028-02-29 2028-01-01 2028-01-31],
                 period("2028-03-01T09:00:00Z", "UTC")
  end

  def manual_workflow
    user = create(:user, :with_company)
    create(:workflow, scope: create(:project, owner: user, company: user.companies.first))
  end

  test "a manual run uses the schedule's own zone across a month boundary" do
    workflow = manual_workflow
    create(:trigger_binding, project: workflow.scope, event_type: TriggerBinding::SCHEDULE_EVENT_TYPE, workflow: workflow, enabled: false,
                             schedule_config: { "cron" => "0 7 1 * *", "timezone" => "Europe/Madrid" })

    context = Schedules::RunContext.manual(workflow, now: Time.utc(2026, 11, 30, 23, 30))

    assert_equal "2026-12-01T00:30:00+01:00", context["fired_at"]
    assert_equal %w[2026-12-01 2026-11-01 2026-11-30 2026-10-01 2026-10-31],
                 context["period"].values_at("month_start", "last_month_start", "last_month_end", "prior_month_start", "prior_month_end")
  end

  test "a manual run on the DST switch day is the local day" do
    workflow = manual_workflow
    create(:trigger_binding, project: workflow.scope, event_type: TriggerBinding::SCHEDULE_EVENT_TYPE, workflow: workflow,
                             schedule_config: { "cron" => "0 7 * * *", "timezone" => "Europe/Madrid" })

    context = Schedules::RunContext.manual(workflow, now: Time.utc(2026, 3, 28, 23, 30))

    assert_equal "2026-03-29T00:30:00+01:00", context["fired_at"]
    assert_equal "2026-03-29", context["period"]["day"]
    assert_equal %w[2026-01-01 2026-01-31], context["period"].values_at("prior_month_start", "prior_month_end")
  end

  test "a manual run of a workflow with no schedule or two gets no period" do
    workflow = manual_workflow
    assert_equal({}, Schedules::RunContext.manual(workflow))

    2.times { |n| create(:trigger_binding, project: workflow.scope, event_type: TriggerBinding::SCHEDULE_EVENT_TYPE, workflow: workflow, schedule_config: { "cron" => "0 7 * * #{n}" }) }
    assert_equal({}, Schedules::RunContext.manual(workflow.reload))
  end

  test "a manual run of a draft reads the schedule of the live workflow" do
    workflow = manual_workflow
    create(:trigger_binding, project: workflow.scope, event_type: TriggerBinding::SCHEDULE_EVENT_TYPE, workflow: workflow,
                             schedule_config: { "cron" => "0 7 * * *", "timezone" => "Europe/Madrid" })
    draft = WorkflowDrafts.open!(workflow, actor: Versions::Actor.ui(workflow.scope.owner))

    context = Schedules::RunContext.manual(draft, now: Time.utc(2026, 11, 30, 23, 30))

    assert_equal "2026-12-01", context.dig("period", "day")
  end

  test "a non-leap February ends on the 28th" do
    assert_equal %w[2027-02-01 2027-03-01], context("2027-03-01T00:00:00Z", "UTC")["period"].values_at("last_month_start", "month_start")
    assert_equal "2027-02-28", context("2027-03-01T00:00:00Z", "UTC")["period"]["last_month_end"]
  end

  test "a Monday fire has its own week and the previous full week" do
    ctx = context("2026-11-23T08:00:00Z", "UTC")["period"]

    assert_equal %w[2026-11-23 2026-11-29 2026-11-16 2026-11-22], ctx.values_at("week_start", "week_end", "last_week_start", "last_week_end")
  end

  test "the date is the one in the trigger's zone, not UTC's" do
    assert_equal "2026-11-27T04:00:00-05:00", context("2026-11-27T09:00:00Z", "America/New_York")["fired_at"]
    assert_equal "2026-11-27", context("2026-11-28T03:00:00Z", "America/New_York")["period"]["day"]
  end

  test "no or unknown time zone is UTC, other events get nothing" do
    assert_equal "2026-11-27T09:00:00Z", context("2026-11-27T09:00:00Z", nil)["fired_at"]
    assert_equal "2026-11-27T09:00:00Z", context("2026-11-27T09:00:00Z", "Mars/Olympus")["fired_at"]
    assert_equal "2026-11-27T09:00:00Z", context("2026-11-27T09:00:00Z", "")["fired_at"]
    assert_equal({}, Schedules::RunContext.call(build(:trigger_event, event_type: "webhook.received"), @binding))
    assert_equal({}, Schedules::RunContext.call(build(:trigger_event, event_type: TriggerBinding::SCHEDULE_EVENT_TYPE), nil))
  end

  test "a missing fired_at falls back to the event's creation time" do
    ctx = context(nil, "Europe/Madrid", created_at: Time.utc(2026, 7, 1, 22, 30))

    assert_equal "2026-07-02T00:30:00+02:00", ctx["fired_at"]
    assert_equal "2026-07-02", ctx["period"]["day"]
  end

  test "New Year in Auckland is already the new year while UTC is still on the old one" do
    assert_equal %w[2026-01-01 2025-12-29 2026-01-04 2025-12-22 2025-12-28 2026-01-01 2026-01-31 2025-12-01 2025-12-31 2025-11-01 2025-11-30],
                 period("2025-12-31T11:30:00Z", "Pacific/Auckland")
  end

  test "a Monday morning in Sao Paulo" do
    assert_equal %w[2026-12-07 2026-12-07 2026-12-13 2026-11-30 2026-12-06 2026-12-01 2026-12-31 2026-11-01 2026-11-30 2026-10-01 2026-10-31],
                 period("2026-12-07T12:00:00Z", "America/Sao_Paulo")
  end
end
