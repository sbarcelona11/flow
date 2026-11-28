# frozen_string_literal: true

require "test_helper"

class PortBindingsRoundTripTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    @other_project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project, name: "Report")
    @producer = create(:step, workflow: @workflow, name: "Produce", position: 1, output_asset_specs: [ { "name" => "summary.md" } ])
    @map = { "notes" => { "output" => { "step" => @producer.id, "file" => "summary.md" }, "creates_dependency" => true },
             "audience" => { "literal" => "the leadership team" } }
    @consumer = create(:step, workflow: @workflow, name: "Draft", position: 2, depends_on_step_ids: [ @producer.id ],
                              port_bindings: @map, composite: { "ref" => "acme/report@1", "instance" => SecureRandom.uuid, "node" => "draft" })
  end

  def reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))

  def duplicate(scope) = WorkflowDuplicator.new(@workflow, target_scope: scope, reviewer: reviewer).duplicate!

  test "legacy step keeps no key in its snapshot" do
    steps = Versions::Snapshot.dump(@workflow)["steps"]

    assert_not steps.first.key?("port_bindings")
    assert_equal @map, steps.second["port_bindings"]

    steps.each { |step| step.delete("port_bindings") }
    snapshot = Versions::Snapshot.dump(@workflow).merge("steps" => steps)
    Versions::Snapshot.restore!(@workflow, snapshot)

    assert_nil @consumer.reload.port_bindings
  end

  test "an empty map keeps its key in the snapshot" do
    @consumer.update!(port_bindings: {})

    assert_equal({}, Versions::Snapshot.dump(@workflow)["steps"].second["port_bindings"])
  end

  test "a map survives snapshot restore" do
    snapshot = Versions::Snapshot.dump(@workflow)
    @consumer.update!(port_bindings: {})

    Versions::Snapshot.restore!(@workflow, snapshot)

    assert_equal @map, @consumer.reload.port_bindings
  end

  test "a map survives a duplicate in the same project, with its output step remapped" do
    copy = duplicate(@project)

    producer = copy.steps.not_deleted.find_by!(name: "Produce")
    consumer = copy.steps.not_deleted.find_by!(name: "Draft")
    assert_equal({ "notes" => { "output" => { "step" => producer.id, "file" => "summary.md" }, "creates_dependency" => true },
                   "audience" => { "literal" => "the leadership team" } }, consumer.port_bindings)
    assert_nil producer.port_bindings
  end

  test "a binding to a step that is not in the copy is dropped, in the same and in another project" do
    gone = create(:step, workflow: @workflow, name: "Gone", position: 3)
    @consumer.update!(port_bindings: @map.merge("extra" => { "output" => { "step" => gone.id, "file" => "x.md" } }))
    gone.soft_delete!

    consumer = duplicate(@project).steps.not_deleted.find_by!(name: "Draft")
    assert_equal %w[audience notes], consumer.port_bindings.keys.sort
    assert_not_includes consumer.port_bindings.to_json, gone.id.to_s

    assert_nil duplicate(@other_project).steps.not_deleted.find_by!(name: "Draft").port_bindings
  end

  test "a copy into another project writes the ports into the text, with the output step remapped" do
    @consumer.update!(instructions: "Summarise {{port:notes}} for {{port:audience}}")
    @consumer.sub_steps.create!(name: "Check", instructions: "Check {{port:audience}}", position: 1)

    copy = duplicate(@other_project)
    producer = copy.steps.not_deleted.find_by!(name: "Produce")
    consumer = copy.steps.not_deleted.find_by!(name: "Draft")

    assert_nil consumer.port_bindings
    assert_equal "Summarise {{output:#{producer.id}:summary.md}} for the leadership team", consumer.instructions
    assert_equal "Check the leadership team", consumer.sub_steps.sole.instructions
  end

  test "a copy into another project is refused while agent text reads a context binding" do
    @consumer.update!(instructions: "Week {{port:week}}", port_bindings: @map.merge("week" => { "context" => "period.week_start" }))

    assert_raises(ActiveRecord::RecordInvalid) { duplicate(@other_project) }
    assert_equal 0, @other_project.workflows.count
  end

  test "a copy into another project leaves no map on a step that has no composite" do
    copy = duplicate(@other_project)
    assert_nil copy.steps.not_deleted.find_by!(name: "Draft").port_bindings

    same = duplicate(@project)
    assert_not_nil same.steps.not_deleted.find_by!(name: "Draft").port_bindings
  end

  test "the exporter leaves out the map of a step with no composite" do
    @consumer.update!(composite: nil)

    exported = export(@project).package.definition["workflows"].sole["steps"]
    assert_not exported.find { |step| step["name"] == "Draft" }.key?("port_bindings")
  end

  test "a map survives drafts translation" do
    steps = Versions::Snapshot.dump(@workflow)["steps"]

    mapped = WorkflowDrafts::Translation.new({ @producer.id => 77 }).specs(steps)
    assert_equal 77, mapped.second["port_bindings"].dig("notes", "output", "step")
    assert_equal "the leadership team", mapped.second["port_bindings"].dig("audience", "literal")
    assert_not mapped.first.key?("port_bindings")

    unmapped = WorkflowDrafts::Translation.new.specs(steps)
    assert_equal "new-#{@producer.id}", unmapped.second["port_bindings"].dig("notes", "output", "step")
  end

  def definition(bindings:, slug: "report")
    consumer = { "key" => "draft", "name" => "Draft", "agent" => "writer", "instructions" => "Write.", "depends_on" => [ "produce" ] }
    consumer["port_bindings"] = bindings unless bindings == :absent
    {
      "format_version" => 1, "namespace" => "acme", "slug" => slug, "version" => 1, "name" => "Report",
      "agents" => [ { "key" => "writer", "name" => "writer", "title" => "Writer", "persona" => "Writes." } ],
      "workflows" => [ { "key" => "flow", "name" => "Flow", "steps" => [
        { "key" => "produce", "name" => "Produce", "agent" => "writer", "instructions" => "Make.",
          "output_asset_specs" => [ { "name" => "summary.md" } ] },
        consumer
      ] } ]
    }
  end

  def install(definition, target)
    template = CatalogTemplate.new.assign_package(Templates::Package.new(definition: definition), commit_sha: SecureRandom.hex(20)).tap(&:save!)
    build = lambda do |digest|
      Templates::Installer.new(catalog_template: template, user: @user, target: { project: target }, idempotency_key: SecureRandom.hex(4),
                               reviewer: reviewer, enable_servers: true, confirmed_digest: digest)
    end
    build.call(build.call(nil).plan.digest).apply
  end

  def export(project) = Templates::Exporter.new(project: project, namespace: "acme", slug: "exported", name: "Exported").call

  test "the exporter writes a stored instance's ports into the text and no map, and the package installs with no port token" do
    consumer = @consumer
    consumer.update!(instructions: "Summarise {{port:notes}} for {{port:audience}}", kind: "agent", port_bindings: @map)
    consumer.sub_steps.create!(name: "Check", instructions: "Check {{port:notes}}", position: 1)

    exported = export(@project).package.definition["workflows"].sole["steps"]
    producer_key = exported.find { |step| step["name"] == "Produce" }["key"]
    draft = exported.find { |step| step["name"] == "Draft" }
    assert_not draft.key?("port_bindings")
    assert_equal "Summarise {{output:#{producer_key}:summary.md}} for the leadership team", draft["instructions"]
    assert_equal "Check {{output:#{producer_key}:summary.md}}", draft["sub_steps"].first["instructions"]

    third = create(:project, company: @company, owner: @user)
    install(export(@project).package.definition, third)
    steps = third.workflows.sole.steps.not_deleted.order(:position).to_a
    assert(steps.none? { |step| step.instructions.to_s.include?("{{port:") || step.sub_steps.any? { |sub| sub.instructions.to_s.include?("{{port:") } })
    assert(steps.all? { |step| step.port_bindings.nil? && step.composite.nil? })
    assert_equal "Summarise {{output:#{steps.first.id}:summary.md}} for the leadership team", steps.last.instructions
  end

  test "the exporter refuses a context binding that agent text reads, like the extractor" do
    @consumer.update!(instructions: "Week of {{port:week}}", port_bindings: @map.merge("week" => { "context" => "period.week_start" }))

    error = assert_raises(Templates::Exporter::ExportError) { export(@project) }
    assert_match(/Draft.*period\.week_start/, error.message)

    @consumer.update!(instructions: "Notes {{port:notes}}")
    @consumer.sub_steps.create!(name: "Check", instructions: "Week {{port:week}}", position: 1)
    assert_raises(Templates::Exporter::ExportError) { export(@project) }
  end

  test "the exporter writes a stored action argument's literal and output into the arguments" do
    operation = create(:api_operation, api_connector: create(:api_connector, scope: @project, name: "billing"), name: "send")
    enable = FeatureFlag.find_or_create_by!(key: "workflow_action_steps")
    enable.overrides.find_or_initialize_by(company: @company).update!(enabled: true, reason: "test")
    Current.feature_snapshot = nil
    action = create(:step, workflow: @workflow, name: "Send", position: 3, kind: "action", depends_on_step_ids: [ @producer.id ],
                           kind_config: { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "read", "output_name" => "sent.json",
                                          "arguments" => { "body" => "{{port:notes}}", "to" => "{{port:audience}}", "since" => "{{port:week}}" } },
                           port_bindings: @map.merge("week" => { "context" => "period.week_start" }))

    exported = export(@project).package.definition["workflows"].sole["steps"].find { |step| step["name"] == action.name }
    producer_key = export(@project).package.definition["workflows"].sole["steps"].find { |step| step["name"] == "Produce" }["key"]

    assert_equal({ "body" => "{{output:#{producer_key}:summary.md}}", "to" => "the leadership team", "since" => "{{context:period.week_start}}" },
                 exported["kind_config"]["arguments"])
  end

  test "a legacy step exports as before" do
    legacy = create(:step, workflow: @workflow, name: "Legacy", position: 3, instructions: "Plain {{port:x}}")

    exported = export(@project).package.definition["workflows"].sole["steps"].find { |step| step["name"] == legacy.name }

    assert_equal "Plain {{port:x}}", exported["instructions"]
    assert_not exported.key?("port_bindings")
  end

  test "the validator refuses a package that carries port_bindings, whatever the value" do
    [ { "notes" => { "output" => { "step" => "produce", "file" => "summary.md" } } }, {}, { "notes" => { "literal" => 3 } },
      { "notes" => { "literal" => "see {{config_item:3}}" } } ].each do |bindings|
      error = assert_raises(Templates::Validator::InvalidPackage) do
        Templates::Validator.validate!(Templates::Package.new(definition: definition(bindings: bindings)))
      end
      assert_match(/workflow flow step draft port_bindings: a package can't carry port bindings/, error.message)
    end

    assert Templates::Validator.validate!(Templates::Package.new(definition: definition(bindings: :absent)))
  end

  test "a package that carries port_bindings is not installable" do
    assert_raises(StandardError) { install(definition(bindings: { "notes" => { "literal" => "x" } }), @other_project) }
    assert_equal 0, @other_project.workflows.count
  end
end
