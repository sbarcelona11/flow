# frozen_string_literal: true

require "test_helper"

class StepApprovalReviewersTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @owner = create(:user, :admin, company: @company)
    @ana = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @owner)
    @project.add_collaborator(@ana)
    @team = create(:project_team, project: @project)
    @workflow = create(:workflow, scope: @project)
  end

  def approval(config)
    build(:step, workflow: @workflow, position: 1, kind: "approval", agent: nil, kind_config: config)
  end

  test "legacy approval config is unchanged" do
    step = approval({ "timeout_seconds" => 3600 })
    step.save!
    assert_equal %w[timeout_seconds on_timeout allow_edit max_revisions], step.kind_config.keys
    assert_equal({ "timeout_seconds" => 3600, "on_timeout" => "fail", "allow_edit" => false, "max_revisions" => 0 }, step.kind_config)
  end

  test "a legacy approval saved again is not changed" do
    step = approval({ "timeout_seconds" => 3600 })
    step.save!
    step.reload
    step.valid?
    assert_not step.changed?
  end

  test "reviewers and notify false are kept, notify true is not stored" do
    reviewers = [ { "type" => "user", "id" => @ana.id }, { "type" => "team", "id" => @team.id } ]
    step = approval({ "reviewers" => reviewers, "notify" => false })
    step.save!
    assert_equal reviewers, step.kind_config["reviewers"]
    assert step.kind_config.key?("notify")
    refute step.kind_config["notify"]

    step = approval({ "reviewers" => reviewers, "notify" => true })
    step.valid?
    assert_not step.kind_config.key?("notify")
    assert_equal reviewers, step.kind_config["reviewers"]
  end

  test "a reviewer named twice is stored once" do
    entry = { "type" => "user", "id" => @ana.id }
    step = approval({ "reviewers" => [ entry, entry.dup ] })
    assert step.valid?
    assert_equal [ entry ], step.kind_config["reviewers"]
  end

  test "an empty list of reviewers is not stored" do
    step = approval({ "reviewers" => [] })
    assert step.valid?
    assert_not step.kind_config.key?("reviewers")
  end

  test "a malformed list is refused" do
    [ "x", [ "x" ], [ { "type" => "role", "id" => 1 } ], [ { "type" => "user", "id" => "1" } ], [ { "type" => "user" } ] ].each do |bad|
      step = approval({ "reviewers" => bad })
      assert_not step.valid?, bad.inspect
      assert_includes step.errors[:kind_config], "reviewers must be a list of {type: user|team, id}"
    end
  end

  test "more than 20 reviewers are refused" do
    step = approval({ "reviewers" => Array.new(21) { |i| { "type" => "user", "id" => i + 1 } } })
    assert_not step.valid?
    assert_includes step.errors[:kind_config], "reviewers can name at most 20 people or teams"
  end

  test "notify must be true or false" do
    step = approval({ "reviewers" => [ { "type" => "user", "id" => @ana.id } ], "notify" => "no" })
    assert_not step.valid?
    assert_includes step.errors[:kind_config], "notify must be true or false"
  end

  test "an ineligible reviewer added by a save is refused, one already there is not" do
    outsider = create(:user, company: @company)
    step = approval({ "reviewers" => [ { "type" => "user", "id" => @ana.id }, { "type" => "user", "id" => outsider.id } ] })
    assert_not step.valid?
    assert_includes step.errors[:kind_config],
                    "reviewers include people or teams who can't decide in this project: #{outsider.id}"

    step = approval({ "reviewers" => [ { "type" => "user", "id" => @ana.id } ] })
    step.save!
    @project.remove_collaborator(@ana)
    step.reload
    step.kind_config = step.kind_config.merge("timeout_seconds" => 7200)
    assert step.valid?, step.errors.full_messages.to_s
  end

  test "a team of another project is refused" do
    other = create(:project_team, project: create(:project, company: @company, owner: @owner))
    step = approval({ "reviewers" => [ { "type" => "team", "id" => other.id } ] })
    assert_not step.valid?
    assert_includes step.errors[:kind_config].join, "can't decide in this project"
  end
end
