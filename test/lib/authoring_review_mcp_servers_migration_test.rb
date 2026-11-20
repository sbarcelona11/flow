# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261118210000_add_authoring_review_to_mcp_servers")

class AuthoringReviewMcpServersMigrationTest < ActiveSupport::TestCase
  def version_for(server, source:, author:, session: nil)
    EntityVersion.insert!({ versionable_type: "MCPServer", versionable_id: server.id, number: 1, event: "created", source: source,
                            author_id: author&.id, terminal_session_id: session, snapshot: {}, created_at: Time.current })
  end

  test "existing servers keep working, keep their real origin, and agent servers that were off wait for review" do
    author = create(:user)
    project = create(:project, :standalone)
    created = Time.utc(2026, 1, 2, 3, 4, 5)
    enabled_agent = create(:mcp_server, :proposed, scope: project)
    disabled_agent = create(:mcp_server, :proposed, scope: project)
    from_api = create(:mcp_server, :proposed, scope: project)
    disabled_web = create(:mcp_server, :disabled, scope: project)
    unversioned = create(:mcp_server, scope: project)
    servers = [ enabled_agent, disabled_agent, from_api, disabled_web, unversioned ]
    servers.each { |server| server.update_columns(created_at: created) }
    version_for(enabled_agent, source: "builder", author: author, session: nil)
    version_for(disabled_agent, source: "mcp", author: author)
    version_for(from_api, source: "api", author: nil)
    version_for(disabled_web, source: "ui", author: author)
    migration = AddAuthoringReviewToMcpServers.new

    ActiveRecord::Migration.suppress_messages do
      migration.migrate(:down)
      MCPServer.connection.execute("UPDATE mcp_servers SET enabled = TRUE WHERE id = #{enabled_agent.id}")
      migration.migrate(:up)
    end

    row = ->(server) { MCPServer.connection.select_one("SELECT origin, created_by_id, reviewed_at, reviewed_by_id, enabled FROM mcp_servers WHERE id = #{server.id}") }
    assert_equal({ "origin" => "builder", "created_by_id" => author.id, "reviewed_at" => created, "reviewed_by_id" => nil, "enabled" => true },
                 row.call(enabled_agent).tap { |r| r["reviewed_at"] = r["reviewed_at"].utc })
    assert_equal [ "mcp", author.id, nil ], row.call(disabled_agent).values_at("origin", "created_by_id", "reviewed_at")
    assert_equal [ "mcp", nil, nil ], row.call(from_api).values_at("origin", "created_by_id", "reviewed_at")
    assert_equal [ "web", author.id, created ], row.call(disabled_web).values_at("origin", "created_by_id", "reviewed_at").tap { |r| r[2] = r[2].utc }
    assert_equal [ "web", nil, true ], row.call(unversioned).values_at("origin", "created_by_id", "enabled")
    assert_not_nil row.call(unversioned)["reviewed_at"]
  ensure
    MCPServer.reset_column_information
  end
end
