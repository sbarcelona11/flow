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

  test "the exporter writes the map by package key and the installer drops it, so no step is left with a map and no composite" do
    bindings = { "notes" => { "output" => { "step" => "produce", "file" => "summary.md" }, "creates_dependency" => true },
                 "audience" => { "literal" => "the leadership team" } }
    install(definition(bindings: bindings), @other_project)

    producer, consumer = @other_project.workflows.sole.steps.not_deleted.order(:position).to_a
    assert_nil consumer.port_bindings
    assert_nil consumer.composite

    consumer.update!(composite: { "ref" => "acme/report@1", "instance" => SecureRandom.uuid, "node" => "draft" },
                     port_bindings: { "notes" => { "output" => { "step" => producer.id, "file" => "summary.md" }, "creates_dependency" => true } })
    exported = export(@other_project).package.definition["workflows"].sole["steps"]
    producer_key = exported.find { |step| step["name"] == "Produce" }["key"]
    assert_equal producer_key, exported.find { |step| step["name"] == "Draft" }.dig("port_bindings", "notes", "output", "step")
    assert_not exported.find { |step| step["name"] == "Produce" }.key?("port_bindings")

    third = create(:project, company: @company, owner: @user)
    install(export(@other_project).package.definition, third)
    assert_nil third.workflows.sole.steps.not_deleted.find_by!(name: "Draft").port_bindings
    assert_nil Step.where(workflow: third.workflows).where.not(port_bindings: nil).first
  end

  test "an empty map in a package is dropped on install and an absent key stays absent" do
    install(definition(bindings: {}), @other_project)
    consumer = @other_project.workflows.sole.steps.not_deleted.find_by!(name: "Draft")
    assert_nil consumer.port_bindings
    consumer.update!(composite: { "ref" => "acme/report@1", "instance" => SecureRandom.uuid, "node" => "draft" }, port_bindings: {})
    assert_equal({}, export(@other_project).package.definition["workflows"].sole["steps"].find { |s| s["name"] == "Draft" }["port_bindings"])

    legacy = create(:project, company: @company, owner: @user)
    install(definition(bindings: :absent, slug: "legacy"), legacy)
    assert_nil legacy.workflows.sole.steps.not_deleted.find_by!(name: "Draft").port_bindings
    legacy.workflows.sole.steps.not_deleted.find_by!(name: "Draft").update!(composite: { "ref" => "acme/report@1", "instance" => SecureRandom.uuid, "node" => "draft" })
    assert_not export(legacy).package.definition["workflows"].sole["steps"].find { |s| s["name"] == "Draft" }.key?("port_bindings")
  end

  test "the validator refuses a binding to an unknown step key and a malformed map" do
    unknown = { "notes" => { "output" => { "step" => "ghost", "file" => "summary.md" } } }
    error = assert_raises(Templates::Validator::InvalidPackage) do
      Templates::Validator.validate!(Templates::Package.new(definition: definition(bindings: unknown)))
    end
    assert_match(/workflow flow step draft port_bindings: unknown key ghost/, error.message)

    assert_raises(Templates::Validator::InvalidPackage) do
      Templates::Validator.validate!(Templates::Package.new(definition: definition(bindings: { "notes" => { "literal" => 3 } })))
    end
  end

  test "the validator refuses a hostile literal or an oversize value before install" do
    [ { "notes" => { "literal" => "see {{config_item:3}}" } }, { "notes" => { "literal" => "a\u0000b" } },
      { "notes" => { "literal" => "{{anything}}" } } ].each do |bindings|
      error = assert_raises(Templates::Validator::InvalidPackage) do
        Templates::Validator.validate!(Templates::Package.new(definition: definition(bindings: bindings)))
      end
      assert_match(/workflow flow step draft port_bindings/, error.message)
    end

    long_file = { "notes" => { "output" => { "step" => "produce", "file" => "#{'a' * 300}.md" } } }
    error = assert_raises(Templates::Validator::InvalidPackage) do
      Templates::Validator.validate!(Templates::Package.new(definition: definition(bindings: long_file)))
    end
    assert_match(/port_bindings/, error.message)
  end
end
