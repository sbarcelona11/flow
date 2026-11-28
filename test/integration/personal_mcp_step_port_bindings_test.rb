# frozen_string_literal: true

require "test_helper"

class PersonalMCPStepPortBindingsTest < ActionDispatch::IntegrationTest
  test "get_workflow_step shows the step's port bindings next to its composite" do
    user = create(:user, :with_company)
    project = create(:project, company: user.companies.first, owner: user)
    workflow = create(:workflow, scope: project)
    map = { "audience" => { "literal" => "the team" } }
    step = create(:step, workflow: workflow, composite: { "ref" => "acme/report@1", "instance" => SecureRandom.uuid, "node" => "draft" },
                         port_bindings: map)

    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call",
                   params: { name: "get_workflow_step", arguments: { project_id: project.id, workflow_id: workflow.id, step_id: step.id } } }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{user.regenerate_mcp_token!}" }

    assert_equal map, JSON.parse(response.parsed_body.dig("result", "content").first["text"])["port_bindings"]
  end
end
