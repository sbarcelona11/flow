# frozen_string_literal: true

require "test_helper"

class ApprovalReviewersPortabilityTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @source_project = create(:project, company: @company, owner: @user)
    @other_project = create(:project, company: @company, owner: @user)
    @source = create(:workflow, scope: @source_project, name: "Source")
    @config = { "timeout_seconds" => 3600, "reviewers" => [ { "type" => "user", "id" => @user.id } ], "notify" => false }
    @approval = create(:step, workflow: @source, name: "Sign off", position: 1, kind: "approval", agent: nil, kind_config: @config)
  end

  def duplicate(scope)
    reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))
    WorkflowDuplicator.new(@source, target_scope: scope, reviewer: reviewer).duplicate!
  end

  test "a copy inside the project keeps the reviewers, one in another project drops them" do
    kept = duplicate(@source_project).steps.not_deleted.find_by!(name: "Sign off").kind_config
    dropped = duplicate(@other_project).steps.not_deleted.find_by!(name: "Sign off").kind_config

    assert_equal @config["reviewers"], kept["reviewers"]
    assert_equal %w[timeout_seconds on_timeout allow_edit max_revisions notify].sort, dropped.keys.sort
    assert_equal [ true, false ], [ dropped.key?("notify"), dropped["notify"] ]
  end

  test "a package export leaves the reviewers out and keeps a placeholder for them" do
    result = Templates::Exporter.new(project: @source_project, namespace: "acme", slug: "exported", name: "Exported").call

    step = result.package.definition["workflows"].first["steps"].first
    assert_equal %w[timeout_seconds on_timeout allow_edit max_revisions notify reviewer_placeholder].sort, step["kind_config"].keys.sort
    assert_equal({ "label" => "Sign off", "required" => true }, step["kind_config"]["reviewer_placeholder"])
  end

  test "a block leaves the reviewers out and says so" do
    result = Modules::Composite::Extractor.new(workflow: @source, step_ids: [ @approval.id ], label: "Sign").manifest

    assert_equal %w[timeout_seconds on_timeout allow_edit max_revisions].sort, result.manifest["graph"]["steps"].first["kind_config"].keys.sort
    assert_includes result.warnings, "Sign off: its reviewers can't be kept in a block; choose them again after inserting."
  end
end
