# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class ExportTemplateTest < ActiveSupport::TestCase
    setup do
      build_authoring_world
      @connector = create(:api_connector, scope: @project, name: "Acme", auth_type: "bearer", auth_config: { "config_item_name" => "BILLING_TOKEN" })
      @operation = create(:api_operation, api_connector: @connector, name: "list_clients", path: "/clients")
    end

    def export(**params)
      run_personal(ExportTemplate, { project_id: @project.id, namespace: "acme", slug: "acme-api", name: "Acme API", workflow_ids: [],
                                     include_board: false }.merge(params))
    end

    test "a connector chosen by id is exported with its operations and the secret by name only" do
      body = assert_ok(export(api_connector_ids: [ @connector.id ]))

      assert_match(/^api_connectors:/, body["template_yaml"])
      assert_match(/config_item_name: BILLING_TOKEN/, body["template_yaml"])
      assert_includes body["notes"].join, "README.md"
      assert_not_includes body.to_json, RestAuthoringToolsHelper::SECRET_VALUE
    end

    test "a module chosen by id is exported as a file under modules/" do
      type = create(:module_definition, scope: @project, kind: "type", namespace: "local", slug: "client", version: 1)

      body = assert_ok(export(module_definition_ids: [ type.id ]))

      assert_equal [ "modules/type/client@1.json" ], body["files"].pluck("path")
      assert_equal "acme", JSON.parse(body["files"].sole["content"])["namespace"]
    end

    test "the tool passes reviewer labels" do
      workflow = create(:workflow, scope: @project, name: "Sign-off")
      approval = create(:step, workflow: workflow, name: "Sign off", position: 1, kind: "approval", agent: nil,
                               kind_config: { "reviewers" => [ { "type" => "user", "id" => @user.id } ] })

      body = assert_ok(export(workflow_ids: [ workflow.id ], reviewer_labels: { approval.id.to_s => " Account manager " }))

      assert_match(/label: Account manager/, body["template_yaml"])
      assert_no_match(/reviewers:/, body["template_yaml"])
    end

    test "a connector waiting for review is refused with the reason, and another project's is not found" do
      waiting = propose_connector!(name: "draft")
      other = create(:project, company: @company, owner: @user)
      foreign = create(:api_connector, scope: other, name: "foreign")

      assert_refused(export(api_connector_ids: [ waiting.id ]), /connector draft is waiting for review; approve it before exporting/)
      assert_refused(export(api_connector_ids: [ foreign.id ]), /is not in this project/)
    end
  end
end
