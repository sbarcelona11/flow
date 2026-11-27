# frozen_string_literal: true

module Demo
  # Loads a ready-made REST connector for JSONPlaceholder, a public test API that needs no sign-in, into a project so a
  # person can try Blocks -> New block end to end (docs/operations/demo-pilot-workflows.md). It goes through the same
  # code as the Add a REST service wizard (Rest::ServiceSetup), so every connector and operation rule applies. The
  # project owner is the reviewer: the task opens a short-lived session for them, the way a person's own review is
  # stamped, and ends it again. Loading again updates the connector and its operations by name.
  class TestConnector
    Refused = Class.new(StandardError)

    DEFAULT_PROJECT = "Demo Alpha"
    CONNECTOR = {
      "name" => "Demo posts API (JSONPlaceholder)", "base_url" => "https://jsonplaceholder.typicode.com", "auth_type" => "none",
      "description" => "A public test API with fake posts. It needs no sign-in and calls the internet, not your data.",
      "enabled" => true
    }.freeze
    OPERATIONS = [
      {
        "name" => "list_posts", "http_method" => "GET", "path" => "/posts", "effect" => "read", "enabled" => true,
        "summary" => "List the sample posts, a page at a time",
        "input_schema" => {
          "type" => "object",
          "properties" => { "query" => { "type" => "object", "properties" => {
            "_page" => { "type" => "integer", "description" => "Page number, starting at 1" },
            "_limit" => { "type" => "integer", "description" => "Posts per page" }
          } } }
        },
        "pagination_config" => { "kind" => "page", "page_param" => "_page", "size_param" => "_limit", "size" => 10, "max_pages" => 3 }
      },
      {
        "name" => "get_post", "http_method" => "GET", "path" => "/posts/{id}", "effect" => "read", "enabled" => true,
        "summary" => "Get one sample post by its id",
        "input_schema" => {
          "type" => "object",
          "properties" => { "path" => { "type" => "object", "properties" => { "id" => { "type" => "integer" } }, "required" => [ "id" ] } }
        }
      },
      {
        "name" => "create_post", "http_method" => "POST", "path" => "/posts", "effect" => "write", "enabled" => true,
        "summary" => "Create a sample post (the test API pretends to save it)",
        "input_schema" => {
          "type" => "object",
          "properties" => { "body" => { "type" => "object", "properties" => {
            "title" => { "type" => "string" }, "body" => { "type" => "string" }, "userId" => { "type" => "integer" }
          }, "required" => %w[title body userId] } }
        }
      }
    ].freeze

    def self.load!(project_id:, env: Rails.env)
      raise Refused, "demo:test_connector only runs in development and test, not in #{env}" unless env.local?

      project = project_id.present? ? Project.find(project_id) : Project.order(:id).find_by!(name: DEFAULT_PROJECT)
      new(project).call
    end

    def self.connector_url(project)
      Rails.application.routes.url_helpers.company_project_api_connectors_url(
        company_slug: project.company.slug, project_id: project.id, host: Settings.domain, protocol: Settings.protocol
      )
    end

    def self.blocks_url(project)
      Rails.application.routes.url_helpers.company_project_module_definitions_url(
        company_slug: project.company.slug, project_id: project.id, host: Settings.domain, protocol: Settings.protocol
      )
    end

    def initialize(project)
      @project = project
    end

    def call
      session = UserSession.start!(user: @project.owner)
      @reviewer = Authoring::Review.web_reviewer(user_session: session)
      ApplicationRecord.transaction do
        connector = ApiConnector.for_project(@project).find_by(name: CONNECTOR["name"])
        connector ? update_connector(connector) : create_connector
      end
    ensure
      session&.revoke!
    end

    private

    def create_connector
      result = Rest::ServiceSetup.create!(project: @project, user: @project.owner, connector: CONNECTOR, operations: OPERATIONS,
                                          blocks: false, reviewer: @reviewer)
      result.connector
    end

    def update_connector(connector)
      @reviewer.restamp!(connector) { connector.update!(CONNECTOR.except("name")) }
      OPERATIONS.each do |attributes|
        operation = connector.api_operations.find_by(name: attributes["name"])
        if operation
          @reviewer.restamp!(operation) { operation.update!(ApiOperation.with_legacy_method(attributes.except("name"))) }
        else
          operation = connector.api_operations.new(ApiOperation.with_legacy_method(attributes))
          @reviewer.stamp!(operation)
          operation.save!
        end
      end
      connector.reload
    end
  end
end
