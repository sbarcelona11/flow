# frozen_string_literal: true

require "test_helper"

module Demo
  class TestConnectorTest < ActiveSupport::TestCase
    NAME = "Demo posts API (JSONPlaceholder)"

    setup do
      @project = create(:project, :standalone)
    end

    def offered_operations
      ApiOperation.joins(:api_connector)
                  .where(api_connectors: { scope_type: "Project", scope_id: @project.id, archived_at: nil })
                  .where(enabled: true).where.not(reviewed_at: nil).where(api_connectors: { enabled: true }).pluck(:name).sort
    end

    test "creates the connector and its three operations waiting for a person's review" do
      connector = TestConnector.new(@project).call

      assert_equal NAME, connector.name
      assert_equal "https://jsonplaceholder.typicode.com", connector.base_url
      assert_equal "none", connector.auth_type
      assert_equal %w[create_post get_post list_posts], connector.api_operations.order(:name).map(&:name)
      [ connector, *connector.api_operations ].each do |record|
        assert_equal "waiting", record.review_state, record.try(:name)
        assert_not record.enabled?
        assert_nil record.reviewed_at
        assert_equal "builder", record.origin
      end
    end

    test "a POST is a write and a GET is a read" do
      operations = TestConnector.new(@project).call.api_operations.index_by(&:name)

      assert_equal %w[write read read], operations.values_at("create_post", "get_post", "list_posts").map(&:effect)
      assert_equal "POST", operations["create_post"].http_method
      assert_equal "/posts/{id}", operations["get_post"].path
    end

    test "list_posts pages through the array body three pages of ten" do
      list = TestConnector.new(@project).call.api_operations.find_by!(name: "list_posts")

      assert_equal({ "kind" => "page", "page_param" => "_page", "size_param" => "_limit", "size" => 10, "max_pages" => 3 },
                   list.pagination_config)
      assert_equal %w[_limit _page], list.input_schema.dig("properties", "query", "properties").keys.sort
    end

    test "the operations are not offered to the Blocks page until a person reviews and enables them" do
      connector = TestConnector.new(@project).call

      assert_empty offered_operations

      session = create(:user_session, user: @project.owner)
      records = [ connector, *connector.api_operations ]
      Authoring::Review.approve!(records, user_session: session, project: @project,
                                         expected_digests: records.to_h { |record| [ record, Authoring::Review.digest_for(record) ] })

      assert_equal %w[create_post get_post list_posts], offered_operations
    end

    test "running it again keeps one connector and leaves its rows as they are" do
      first = TestConnector.new(@project).call
      first.api_operations.find_by!(name: "get_post").update_column(:summary, "Edited by hand")
      stamps = [ first, *first.api_operations ].map { |record| [ record.id, record.updated_at ] }

      second = assert_no_difference -> { ApiConnector.count } do
        assert_no_difference -> { ApiOperation.count } do
          assert_no_difference -> { Audit.count } do
            TestConnector.new(@project).call
          end
        end
      end

      assert_equal first.id, second.id
      assert_equal "Edited by hand", second.api_operations.find_by!(name: "get_post").summary
      assert_equal stamps, [ second, *second.api_operations ].map { |record| [ record.id, record.reload.updated_at ] }
    end

    test "running it again adds an operation that was removed, as a proposal" do
      first = TestConnector.new(@project).call
      first.api_operations.find_by!(name: "create_post").destroy!

      assert_difference -> { ApiOperation.count }, 1 do
        TestConnector.new(@project).call
      end
      assert_equal "waiting", first.api_operations.find_by!(name: "create_post").review_state
    end

    test "it starts no session" do
      assert_no_difference -> { UserSession.count } do
        TestConnector.new(@project).call
      end
    end

    test "load! takes the project PROJECT_ID names, or Demo Alpha when none is named" do
      demo_alpha = create(:project, :standalone, name: "Demo Alpha")

      assert_equal @project, TestConnector.load!(project_id: @project.id.to_s).scope
      assert_equal demo_alpha, TestConnector.load!(project_id: nil).scope
    end

    test "load! refuses to run in production" do
      production = ActiveSupport::EnvironmentInquirer.new("production")

      error = assert_raises(TestConnector::Refused) { TestConnector.load!(project_id: @project.id, env: production) }
      assert_match(/production/, error.message)
      assert_equal 0, ApiConnector.for_project(@project).count
    end

    test "the URLs point at the connectors page and the Blocks page" do
      prefix = "/company/#{@project.company.slug}/projects/#{@project.id}"

      assert_equal "#{prefix}/api_connectors", URI(TestConnector.connector_url(@project)).path
      assert_equal "#{prefix}/module_definitions", URI(TestConnector.blocks_url(@project)).path
    end
  end
end
