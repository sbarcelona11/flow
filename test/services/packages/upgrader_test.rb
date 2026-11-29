# frozen_string_literal: true

require "test_helper"

# Upgrading an install of a package with REST connectors and blocks to a newer version (C13): the plan, its blockers and
# callouts, and an apply that does exactly the confirmed plan or nothing.
class Packages::UpgraderTest < ActiveSupport::TestCase
  include PackageUpgradeHelper

  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
    @session = UserSession.start!(user: @user)
    @v1 = record_version(px(1))
    @install = install_px(@v1, project: @project, session: @session)
    @connector = ApiConnector.for_project(@project).sole
    @list = @connector.api_operations.find_by!(name: "list_items")
    @workflow = create(:workflow, scope: @project, name: "Weekly")
  end

  def upgrader(to, install: @install) = Packages::Upgrader.new(install: install.reload, to: to, user: @user)

  def reviewer = Authoring::Review.web_reviewer(user_session: @session)

  def apply(to, acknowledged: true, confirmed_secrets: [], approve_created: true)
    plan = upgrader(to).plan
    upgrader(to).apply!(reviewer: reviewer, confirmed_digest: plan.digest, acknowledged: acknowledged, confirmed_secrets: confirmed_secrets) do |result|
      approve_all(result.created_records, project: @project, session: @session) if approve_created
    end
  end

  def action_step(operation, block: nil, effect: "read")
    config = { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => effect, "block" => block }.compact
    @workflow.steps.create!(name: "List", position: @workflow.steps.count + 1, kind: "action", kind_config: config)
  end

  test "update available names only a newer, unrevoked version of the same package and source" do
    assert_nil Packages::Upgrader.available(@install)

    v2 = record_version(px(2))
    record_version(Templates::Package.new(definition: px(3).definition.merge("slug" => "other"), files: px(3).files))
    assert_equal v2, Packages::Upgrader.available(@install)

    v3 = record_version(px(3))
    v3.revoke!(kind: "withdrawn", reason: "broken", by: @user)
    assert_equal v2, Packages::Upgrader.available(@install)

    other = create(:company)
    other.update!(slug: "acme")
    record_version(px(4), company: other, publisher: create(:user))
    assert_equal v2, Packages::Upgrader.available(@install), "another company's private package of the same name is not an update"
  end

  test "the plan lists a changed host, operations added, removed and changed, the new block and its port diff" do
    ops = operations(list_items: { "name" => "list_items", "http_method" => "GET", "path" => "/items", "effect" => "send",
                                   "input_schema" => { "type" => "object" } },
                     create_item: nil)
    ops << { "name" => "archive_item", "http_method" => "DELETE", "path" => "/items/archive", "effect" => "irreversible", "input_schema" => { "type" => "object" } }
    v2 = record_version(px(2, connectors: [ connector(host: "api2.example.com", ops: ops) ],
                              blocks: [ list_block(2, "ports" => { "in" => {}, "out" => { "rows" => "aixle/string@1" } }) ]))

    plan = upgrader(v2).plan

    assert_empty plan.blockers
    row = plan.connectors.sole
    assert_equal [ "update", "api.example.com", "api2.example.com" ], row.values_at(:action, :host_from, :host_to)
    assert_includes row[:changes], "Calls api2.example.com instead of api.example.com"
    assert_equal({ "list_items" => "change", "create_item" => "remove", "archive_item" => "add" },
                 row[:operations].to_h { |operation| [ operation[:name], operation[:action] ] })
    assert_includes row[:operations].find { |operation| operation[:name] == "list_items" }[:changes], "Its effect is raised from read to send"
    assert_equal %w[host_changed secret_destination effect_raised effect_raised], plan.callouts.map { |callout| callout[:kind] }
    assert_equal [ "PX_TOKEN", "confirm", "PX_TOKEN_2" ], plan.secrets.sole.values_at(:item, :status, :fallback)
    block = plan.modules.sole
    assert_equal [ "create", "acme/list-items@1" ], block.values_at(:action, :previous)
    assert_equal [ [ "out_added", "rows" ], [ "out_removed", "items" ] ],
                 block[:diff][:changes].map { |change| change.values_at(:kind, :name) }
  end

  test "apply is refused while a step targets an operation the new version removes, and nothing changes" do
    create_op = @connector.api_operations.find_by!(name: "create_item")
    action_step(create_op, effect: "write")
    v2 = record_version(px(2, connectors: [ connector(ops: operations(create_item: nil)) ]))

    plan = upgrader(v2).plan
    assert_equal [ "Weekly / List targets Px API / create_item, which version 2 removes" ], plan.blockers

    error = assert_raises(Packages::Upgrader::Blocked) do
      upgrader(v2).apply!(reviewer: reviewer, confirmed_digest: plan.digest, acknowledged: true)
    end
    assert_match(/create_item, which version 2 removes/, error.message)
    assert_equal [ 1, true ], [ @project.template_installs.count, create_op.reload.enabled ]
  end

  test "apply adds v2 next to v1, updates the connector in place, and a step on v1 still validates" do
    step = action_step(@list, block: "acme/list-items@1")
    ops = operations(create_item: nil) + [ { "name" => "update_item", "http_method" => "PATCH", "path" => "/items/current",
                                              "effect" => "write", "input_schema" => { "type" => "object" } } ]
    v2 = record_version(px(2, connectors: [ connector(ops: ops, "description" => "Version two") ]))

    result = apply(v2)

    new_install = result.install
    assert_equal [ @install, v2 ], [ new_install.upgraded_from, new_install.package_version ]
    @connector.reload
    assert_equal [ new_install.id, "Version two", true, @user ], [ @connector.template_install_id, @connector.description, @connector.enabled, @connector.reviewed_by ]
    assert_equal [ new_install.id, true ], [ @list.reload.template_install_id, @list.enabled ]
    assert_equal false, @connector.api_operations.find_by!(name: "create_item").enabled # rubocop:disable Minitest/RefuteFalse
    added = @connector.api_operations.find_by!(name: "update_item")
    assert_equal [ "package", new_install.id, true ], [ added.origin, added.template_install_id, added.enabled ]
    blocks = ModuleDefinition.for_project(@project).where(slug: "list-items").order(:version)
    assert_equal [ [ 1, true, @install.id ], [ 2, true, new_install.id ] ], blocks.map { |definition| [ definition.version, definition.enabled, definition.template_install_id ] }
    assert_equal [ "ApiConnector", @connector.id ], blocks.last.connection_binding
    assert_equal "acme/list-items@1", step.reload.kind_config["block"], "steps never move by themselves"
    assert step.valid?, step.errors.full_messages.to_sentence
    assert_equal "valid", Modules::Registry.new(@project).block("acme/list-items@1").status
    audit = Audit.find_by!(action: "package.upgraded")
    assert_equal [ new_install, "acme/px-api@1", "acme/px-api@2" ], [ audit.auditable, audit.audited_changes["from"], audit.audited_changes["to"] ]
    assert_equal({ "ApiOperation" => 1, "ModuleDefinition" => 1 }, audit.audited_changes["created"])
    assert_equal [ "authoring.approved" ], Audit.where(auditable: @connector).order(:id).last(1).map(&:action)
  end

  test "an operation renamed at the same method and path keeps its row, so steps keep targeting it" do
    step = action_step(@list)
    ops = operations(list_items: nil) + [ { "name" => "fetch_items", "http_method" => "GET", "path" => "/items", "effect" => "read",
                                            "input_schema" => { "type" => "object", "properties" => { "query" => { "type" => "object" } } } } ]
    v2 = record_version(px(2, connectors: [ connector(ops: ops) ], blocks: [ list_block(2, "uses" => { "transport" => "rest", "connection" => CONNECTOR, "operation" => "fetch_items" }) ]))

    plan = upgrader(v2).plan
    assert_empty plan.blockers
    assert_includes plan.callouts.map { |callout| callout[:kind] }, "operation_renamed"
    apply(v2)

    assert_equal "fetch_items", @list.reload.name
    assert_equal @list.id, step.reload.kind_config["api_operation_id"]
    assert_equal "valid", Modules::Registry.new(@project).block("acme/list-items@2").status
  end

  test "an operation that starts fetching results from a new host is a new-host change, and apply stores the section" do
    async = { "handle" => { "body_path" => "id" },
              "status" => { "path" => "/items/{handle}", "state_path" => "status", "done_values" => [ "ok" ], "failed_values" => [ "bad" ] },
              "result" => { "result_url_path" => "output.url", "content_types" => [ "image/png" ] },
              "result_hosts" => [ "files.acme-cdn.com" ], "deadline_seconds" => 900 }
    v2 = record_version(px(2, connectors: [ connector(ops: operations(create_item: operations.last.merge("async" => async))) ]))

    plan = upgrader(v2).plan

    assert_empty plan.blockers
    row = plan.connectors.sole[:operations].find { |operation| operation[:name] == "create_item" }
    assert_equal "change", row[:action]
    assert_includes row[:changes], "Fetches results from files.acme-cdn.com"
    assert_includes plan.callouts.map { |callout| callout[:kind] }, "new_host"

    apply(v2)

    assert_equal async, @connector.api_operations.find_by!(name: "create_item").async_config
  end

  test "a pagination change is an operation change" do
    pagination = { "kind" => "cursor", "cursor_param" => "after", "next_cursor_path" => "meta.next", "items_path" => "data" }
    v2 = record_version(px(2, connectors: [ connector(ops: operations(list_items: operations.first.merge("pagination" => pagination))) ]))

    plan = upgrader(v2).plan

    assert_empty plan.blockers
    row = plan.connectors.sole[:operations].find { |operation| operation[:name] == "list_items" }
    assert_equal "change", row[:action]
    assert_equal pagination, row[:fields]["pagination_config"]

    apply(v2)

    assert_equal pagination, @list.reload.pagination_config
  end

  test "a fresh install stores the shipped response file" do
    file = [ { "data_path" => "image", "content_types" => %w[image/png], "ai_generated" => true } ]
    shipped = record_version(px(5, connectors: [ connector(ops: operations(create_item: operations.last.merge("response_files" => file))) ]))
    other = create(:project, company: @company, owner: @user)

    install = install_px(shipped, project: other, session: @session)

    stored = ApiConnector.for_project(other).sole.api_operations.find_by!(name: "create_item")
    assert_equal file, stored.response_files
    assert_nil ApiConnector.for_project(other).sole.api_operations.find_by!(name: "list_items").response_files

    changed = file.map { |entry| entry.merge("max_bytes" => 1_000_000) }
    v6 = record_version(px(6, connectors: [ connector(ops: operations(create_item: operations.last.merge("response_files" => changed))) ]))
    row = upgrader(v6, install: install).plan.connectors.sole[:operations].find { |operation| operation[:name] == "create_item" }
    assert_equal "change", row[:action]
    assert_includes row[:changes], "Its image output changes"

    v7 = record_version(px(7, connectors: [ connector(ops: operations(create_item: operations.last.merge("response_files" => file))) ]))
    row = upgrader(v7, install: install).plan.connectors.sole[:operations].find { |operation| operation[:name] == "create_item" }
    assert_equal "keep", row[:action]
  end

  test "an upgrade that removes the response file clears the row and lists the change" do
    file = [ { "data_path" => "image", "content_types" => %w[image/png], "ai_generated" => true } ]
    with_file = record_version(px(2, connectors: [ connector(ops: operations(create_item: operations.last.merge("response_files" => file))) ]))
    upgraded = apply(with_file).install
    create = @connector.api_operations.find_by!(name: "create_item")
    assert_equal file, create.response_files

    without = record_version(px(3, connectors: [ connector(ops: operations(create_item: operations.last)) ]))
    row = upgrader(without, install: upgraded).plan.connectors.sole[:operations].find { |operation| operation[:name] == "create_item" }
    assert_equal "change", row[:action]
    assert_includes row[:changes], "Its image output changes"
    plan = upgrader(without, install: upgraded).plan
    upgrader(without, install: upgraded).apply!(reviewer: reviewer, confirmed_digest: plan.digest, acknowledged: true, confirmed_secrets: []) { nil }

    assert_nil create.reload.response_files
  end

  test "a changed response file is listed and needs review" do
    file = { "data_path" => "image", "content_types" => %w[image/png], "ai_generated" => true }
    v2 = record_version(px(2, connectors: [ connector(ops: operations(create_item: operations.last.merge("response_files" => [ file ]))) ]))

    plan = upgrader(v2).plan

    assert_empty plan.blockers
    row = plan.connectors.sole[:operations].find { |operation| operation[:name] == "create_item" }
    assert_equal "change", row[:action]
    assert_includes row[:changes], "Its image output changes"
    assert_equal [ file ], row[:fields]["response_files"]

    apply(v2)

    create = @connector.api_operations.find_by!(name: "create_item")
    assert_equal [ file ], create.response_files
  end

  test "a connector's new rate limit is shown in the plan and applied" do
    limit = { "requests" => 5, "per_seconds" => 60 }
    v2 = record_version(px(2, connectors: [ connector(rate_limit: limit) ]))

    assert_includes upgrader(v2).plan.connectors.sole[:changes], "Its rate limit changes"

    apply(v2)

    assert_equal limit, @connector.reload.rate_limit
  end

  test "a secret follows a new host only when the person confirms that pair" do
    v2 = record_version(px(2, connectors: [ connector(host: "api2.example.com") ]))

    apply(v2)

    assert_equal({ "config_item_name" => "PX_TOKEN_2" }, @connector.reload.auth_config)
    assert_equal [ "secret:PX_TOKEN_2" ], @project.template_installs.order(:id).last.setup_items.pluck(:ref)
  end

  test "a confirmed secret keeps its Config Item and the confirmation is audited" do
    v2 = record_version(px(2, connectors: [ connector(host: "api2.example.com") ]))

    apply(v2, confirmed_secrets: [ "px.config_item_name" ])

    assert_equal({ "config_item_name" => "PX_TOKEN" }, @connector.reload.auth_config)
    assert_equal [ [ "PX_TOKEN → api2.example.com" ] ], Audit.where(action: "authoring.secret_bound", auditable: @connector).map { |audit| audit.audited_changes["bindings"] }
  end

  test "callouts must be acknowledged, a stale digest and a missing web session are refused, and nothing changes" do
    v2 = record_version(px(2, connectors: [ connector(host: "api2.example.com") ]))
    plan = upgrader(v2).plan

    assert_raises(Packages::Upgrader::NotAcknowledged) { upgrader(v2).apply!(reviewer: reviewer, confirmed_digest: plan.digest) }
    assert_raises(Packages::Upgrader::PlanChanged) { upgrader(v2).apply!(reviewer: reviewer, confirmed_digest: "0" * 64, acknowledged: true) }
    assert_raises(Packages::Upgrader::NotAllowed) { upgrader(v2).apply!(reviewer: nil, confirmed_digest: plan.digest, acknowledged: true) }
    other = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: create(:user)))
    assert_raises(Packages::Upgrader::NotAllowed) { upgrader(v2).apply!(reviewer: other, confirmed_digest: plan.digest, acknowledged: true) }

    @connector.update_columns(description: "edited meanwhile")
    assert_raises(Packages::Upgrader::PlanChanged) { upgrader(v2).apply!(reviewer: reviewer, confirmed_digest: plan.digest, acknowledged: true) }
    assert_equal [ 1, "api.example.com" ], [ @project.template_installs.count, @connector.reload.host ]
  end

  test "an edit made in the project after install is called out before the upgrade replaces it" do
    @list.update_columns(summary: "Our own summary")
    v2 = record_version(px(2))

    plan = upgrader(v2).plan

    assert_equal [ "local_edit" ], plan.callouts.map { |callout| callout[:kind] }
    assert_match(/operation list_items/, plan.callouts.sole[:message])
  end

  test "a held or rejected higher version is neither offered nor accepted as a target" do
    held = record_version(px(2))
    rejected = record_version(px(3))
    held.update_columns(review_state: "held")
    rejected.update_columns(review_state: "rejected")

    assert_nil Packages::Upgrader.available(@install)
    assert_not Packages::Upgrader.candidates(@install).exists?(id: [ held.id, rejected.id ])
    [ held, rejected ].each do |target|
      assert_includes upgrader(target).plan.blockers, "#{target.ref} is not a newer version of #{@install.identifier}"
    end

    held.update_columns(review_state: "approved")
    assert_equal held, Packages::Upgrader.available(@install)
  end

  test "a revoked target is refused, and one revoked between plan and apply refuses the apply" do
    v2 = record_version(px(2))
    plan = upgrader(v2).plan
    assert_empty plan.blockers

    v2.revoke!(kind: "revoked", reason: "leaks data", by: @user)

    assert_includes upgrader(v2).plan.blockers, "version 2 was revoked by its publisher: leaks data"
    assert_raises(Packages::Upgrader::PlanChanged) { upgrader(v2).apply!(reviewer: reviewer, confirmed_digest: plan.digest, acknowledged: true) }
    assert_equal 1, @project.template_installs.count
  end

  test "an install whose version was revoked is not upgraded in place, even to a newer unrevoked version" do
    v2 = record_version(px(2))
    @v1.revoke!(kind: "revoked", reason: "leaks data", by: @user)
    Packages::RevocationSweepJob.perform_now([ @v1.id ])

    assert_includes upgrader(v2).plan.blockers, "version 1 was revoked by its publisher; uninstall it instead"
    assert_nil Packages::Upgrader.available(@install.reload)
  end

  test "rows still waiting for review, a run in progress, and a refused approval each leave the install as it was" do
    v2 = record_version(px(2, connectors: [ connector(description: "two") ]))
    @list.update_columns(reviewed_at: nil, enabled: false)
    assert_equal [ "1 row of version 1 still waits for review; approve or reject it first" ], upgrader(v2).plan.blockers
    @list.update_columns(reviewed_at: Time.current, enabled: true)
    action_step(@list)
    run = create(:workflow_run, workflow: @workflow, project: @project, state: "running")

    assert_match(/run of Weekly \(##{run.id}\) is in progress/, upgrader(v2).plan.blockers.sole)

    run.update_columns(state: "completed")
    v3 = record_version(px(2, connectors: [ connector(description: "two") ]).then { |package| Templates::Package.new(definition: package.definition.merge("version" => 3), files: package.files) })
    plan = upgrader(v3).plan
    assert_raises(Authoring::Review::ContentChanged) do
      upgrader(v3).apply!(reviewer: reviewer, confirmed_digest: plan.digest, acknowledged: true) do |result|
        Authoring::Review.approve!(result.created_records, user_session: @session, project: @project,
                                                           expected_digests: result.created_records.to_h { |record| [ record, "stale" ] })
      end
    end
    assert_equal [ 1, nil ], [ @project.template_installs.count, @connector.reload.description ]
  end

  test "a version whose module ref is taken by other content, or that needs an uninstalled dependency, is blocked" do
    changed = list_block(1, "label" => "Changed")
    v2 = record_version(px(2, blocks: [ changed ]))

    assert_includes upgrader(v2).plan.blockers, "acme/list-items@1 is already in this project with other content; a module version can't be replaced"

    dependency = api_package("dep-api", host: "dep.example.com")
    record_version(dependency)
    package = px(3)
    v3 = record_version(Templates::Package.new(definition: package.definition.deep_merge("requires" => { "packages" => [ package_requirement(dependency) ] }),
                                               files: package.files))
    assert_includes upgrader(v3).plan.blockers, "it needs acme/dep-api@1, which is not installed in this project; install it first"
  end

  test "the same upgrader re-reads the rows when it applies, so an edit after its plan is caught" do
    v2 = record_version(px(2))
    same = upgrader(v2)
    plan = same.plan
    @list.update_columns(summary: "edited after the plan")

    assert_raises(Packages::Upgrader::PlanChanged) { same.apply!(reviewer: reviewer, confirmed_digest: plan.digest, acknowledged: true) }
  end

  test "another port on the same host is another destination for the secret" do
    v2 = record_version(px(2, connectors: [ connector(host: "api.example.com:8443") ]))

    plan = upgrader(v2).plan

    assert_equal [ "confirm", "api.example.com:8443" ], plan.secrets.sole.values_at(:status, :host_to)
    assert_includes plan.callouts.map { |callout| callout[:kind] }, "host_changed"
  end

  def connected_oauth_install(**config)
    project = create(:project, company: @company, owner: @user)
    bindings = PackageUpgradeHelper::OAUTH_ITEMS.to_h { |name| [ name, { "value" => "v-#{name.downcase}" } ] }
    install = install_px(record_version(oauth_px(10, **config)), project: project, session: @session, bindings: bindings)
    connector = ApiConnector.for_project(project).sole
    create(:oauth_credential, :for_connector, api_connector: connector)
    [ project, install, connector ]
  end

  test "a new token host asks to reconnect, and the acknowledged apply forgets the credential" do
    project, install, connector = connected_oauth_install
    v2 = record_version(oauth_px(11, token_host: "login.example.com"))
    plan = upgrader(v2, install: install).plan

    assert_empty plan.blockers
    reconnect = plan.callouts.select { |callout| callout[:kind] == "reconnect" }
    assert_equal [ "Px API must be connected again after the upgrade: its sign-in settings (server, scopes, client or flow) change" ], reconnect.pluck(:message)
    assert_includes plan.connectors.sole[:changes], "Must be connected again"
    assert_raises(Packages::Upgrader::NotAcknowledged) { upgrader(v2, install: install).apply!(reviewer: reviewer, confirmed_digest: plan.digest) }
    assert_equal 1, OauthCredential.for_api_connector(connector).count

    upgrader(v2, install: install).apply!(reviewer: reviewer, confirmed_digest: plan.digest, acknowledged: true)

    assert_equal "login.example.com", Packages::ConnectorRules.url_host(connector.reload.auth_config["token_url"])
    assert_equal 0, OauthCredential.for_api_connector(connector).count
    assert_equal project, connector.scope
  end

  test "new scopes ask to reconnect" do
    _project, install, = connected_oauth_install

    plan = upgrader(record_version(oauth_px(11, scopes: %w[read write])), install: install).plan

    assert_equal [ "reconnect" ], plan.callouts.pluck(:kind)
  end

  test "a changed token_auth asks to reconnect and needs the acknowledgement" do
    _project, install, connector = connected_oauth_install
    v2 = record_version(oauth_px(11, token_auth: "basic"))
    plan = upgrader(v2, install: install).plan

    assert_equal [ "reconnect" ], plan.callouts.pluck(:kind)
    assert_includes plan.connectors.sole[:changes], "Must be connected again"
    assert_raises(Packages::Upgrader::NotAcknowledged) { upgrader(v2, install: install).apply!(reviewer: reviewer, confirmed_digest: plan.digest) }
    assert_equal 1, OauthCredential.for_api_connector(connector).count
  end

  test "an unchanged oauth2 connector keeps its credential" do
    _project, install, connector = connected_oauth_install
    v2 = record_version(oauth_px(11))
    plan = upgrader(v2, install: install).plan

    assert_empty plan.callouts
    upgrader(v2, install: install).apply!(reviewer: reviewer, confirmed_digest: plan.digest, acknowledged: true)

    assert_equal 1, OauthCredential.for_api_connector(connector.reload).count
    assert_equal 11, connector.template_install.version
  end

  test "a token host change asks to confirm both the client id and the client secret item" do
    _project, install, connector = connected_oauth_install

    plan = upgrader(record_version(oauth_px(11, token_host: "login.example.com")), install: install).plan

    assert_equal [ [ "PX_CLIENT_ID", "confirm", "auth.example.com", "login.example.com" ],
                   [ "PX_CLIENT_SECRET", "confirm", "auth.example.com", "login.example.com" ] ],
                 plan.secrets.map { |secret| secret.values_at(:name, :status, :host_from, :host_to) }
    assert_equal "api.example.com", connector.host
  end

  test "an upgraded version whose composite links a project file is a blocker" do
    composite = { "kind" => "block", "format_version" => 1, "namespace" => "acme", "slug" => "post", "version" => 1, "label" => "Post",
                  "executor" => "composite", "ports" => { "in" => {}, "out" => {} },
                  "graph" => { "steps" => [ { "key" => "post", "kind" => "action", "name" => "Post",
                                              "kind_config" => { "target" => "rest_operation", "api_connector" => "px", "api_operation" => "list_items",
                                                                 "effect" => "read", "arguments" => { "u" => { "$link" => "{{asset:logo}}" } } } } ] } }
    v2 = record_version(px(2, blocks: [ list_block(2), composite ]))

    assert(upgrader(v2).plan.blockers.any? { |blocker| blocker.include?("link a step's output instead") })
  end
end
