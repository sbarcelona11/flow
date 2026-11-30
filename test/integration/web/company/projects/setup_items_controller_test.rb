# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::SetupItemsControllerTest < ActionDispatch::IntegrationTest
  include CanvasTemplateHelper
  include PackageHelper

  setup do
    @scenario = WorkflowCanvasScenario.new.build
    @admin = @scenario.user
    canvas = build_canvas_workflow(@scenario)
    make_canvas_connector_oauth(canvas.connector)
    @project = create(:project, company: @scenario.company, owner: @admin)
    resolve_hosts_publicly!
    @install = install_canvas_template!(@scenario, target: @project, reviewer_labels: { canvas.review.id => "Account manager" }).install
    @review = @project.workflows.sole.steps.not_deleted.find_by!(kind: "approval")
    @member = create(:user, :employee, :onboarding_completed, company: @scenario.company)
    @project.add_collaborator(@member)
    @outsider = create(:user, :employee, :onboarding_completed)
    sign_in_as(@admin)
  end

  def item(kind) = @install.setup_items.find_by!(kind: kind)
  def item_path(item) = company_project_template_install_setup_item_path(@project, @install, item)
  def connect_item_props = inertia_props_for_item("connect")

  def inertia_props_for_item(kind)
    get company_project_template_install_path(@project, @install)
    assert_response :success
    found = nil
    assert_inertia_props { |props| (found = props[:items].find { |entry| entry[:kind] == kind }) }
    found
  end

  test "set_reviewers saves the reviewers the page sends" do
    patch item_path(item("reviewers")), params: { operation: "set_reviewers", reviewers: [ { type: "user", id: @member.id.to_s } ] }, as: :json

    assert_redirected_to company_project_template_install_path(@project, @install)
    assert_nil flash[:alert]
    assert_equal [ { "type" => "user", "id" => @member.id } ], @review.reload.kind_config["reviewers"]
    assert_equal "done", item("reviewers").status
  end

  test "set_reviewers refuses someone outside the project and keeps the item open" do
    patch item_path(item("reviewers")), params: { operation: "set_reviewers", reviewers: [ { type: "user", id: @outsider.id } ] }, as: :json

    assert_match(/can't decide in this project/, flash[:alert])
    assert_nil @review.reload.kind_config["reviewers"]
    assert_equal "pending", item("reviewers").status
  end

  test "set_reviewers with nothing chosen is an alert" do
    patch item_path(item("reviewers")), params: { operation: "set_reviewers", reviewers: [] }, as: :json

    assert_equal "Choose at least one person or team", flash[:alert]
  end

  test "the page offers the people and teams the project may choose, and a connect path to the person who may connect" do
    get company_project_template_install_path(@project, @install)

    assert_inertia_props do |props|
      props[:reviewerOptions][:users].pluck(:id).include?(@member.id) && props[:reviewerOptions][:users].pluck(:id).exclude?(@outsider.id)
    end
    connect = connect_item_props
    assert_equal "/oauth/api_connectors/#{item('connect').detail['connector_id']}/connect?return_to=#{CGI.escape(company_project_template_install_path(@project, @install))}",
                 connect[:detail][:connectPath]
  end

  test "a read-only member is refused set_reviewers" do
    viewer = create(:user, :viewer, :onboarding_completed, company: @scenario.company, password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(viewer)
    sign_in_as(viewer)

    patch item_path(item("reviewers")), params: { operation: "set_reviewers", reviewers: [ { type: "user", id: @member.id } ] }, as: :json

    assert_equal "You are not authorized to perform this action.", flash[:alert]
    assert_nil @review.reload.kind_config["reviewers"]
    assert_equal "pending", item("reviewers").status
  end

  test "dismissing a connection is refused with the reason" do
    patch item_path(item("connect")), params: { operation: "dismiss" }, as: :json

    assert_match(/can't be skipped/, flash[:alert])
    assert_equal "pending", item("connect").status
  end

  test "a member who may not edit connectors sees no connect path" do
    viewer = create(:user, :viewer, :onboarding_completed, company: @scenario.company, password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(viewer)
    sign_in_as(viewer)

    assert_nil connect_item_props[:detail][:connectPath]
  end
end
