# frozen_string_literal: true

require "test_helper"

# The first-wave connector packages under catalog/templates/ (docs/operations/first-wave-connectors.md). They are laid
# out as the templates repository is, so they must pass the checks the catalog sync and the repository's CI apply, and
# install into a project the way any public package does: proposed, switched off and not connected.
class Templates::FirstWaveConnectorsTest < ActiveSupport::TestCase
  include CompositeHelper

  ROOT = Rails.root.join("catalog")
  NAMESPACE = "aixle-connectors"
  GOOGLE_AUTH = { token: "oauth2.googleapis.com", authorize: "accounts.google.com" }.freeze

  # Per package: each connector's API host and sign-in hosts, and each operation's effect (with the paginated ones).
  # Exact on purpose, so a mistyped host or a lowered effect fails here.
  PACKAGES = {
    "google-analytics-4" => {
      connectors: { "google_analytics" => { host: "analyticsdata.googleapis.com", **GOOGLE_AUTH } },
      effects: { "run_report" => "write", "get_metadata" => "read", "run_realtime_report" => "write" },
      paginated: []
    },
    "google-search-console" => {
      connectors: { "search_console" => { host: "www.googleapis.com", **GOOGLE_AUTH } },
      effects: { "list_sites" => "read", "query_search_analytics" => "write", "list_sitemaps" => "read" },
      paginated: []
    },
    "google-drive-docs" => {
      connectors: { "google_drive" => { host: "www.googleapis.com", **GOOGLE_AUTH }, "google_docs" => { host: "docs.googleapis.com", **GOOGLE_AUTH } },
      effects: { "list_files" => "read", "get_file" => "read", "create_file" => "write", "create_document" => "write", "get_document" => "read",
                 "append_to_document" => "write" },
      paginated: %w[list_files]
    },
    "hubspot-crm" => {
      connectors: { "hubspot" => { host: "api.hubapi.com", token: "api.hubapi.com", authorize: "app.hubspot.com" } },
      effects: { "list_contacts" => "read", "list_deals" => "read", "list_companies" => "read", "search_contacts" => "write", "create_contact" => "write" },
      paginated: %w[list_contacts list_deals list_companies]
    },
    "linkedin" => {
      connectors: { "linkedin" => { host: "api.linkedin.com", token: "www.linkedin.com", authorize: "www.linkedin.com" } },
      effects: { "get_userinfo" => "read", "create_post" => "send" },
      paginated: []
    },
    "slack" => {
      connectors: { "slack" => { host: "slack.com", token: "slack.com", authorize: "slack.com" } },
      effects: { "post_message" => "send", "list_channels" => "read", "list_users" => "read", "get_channel_history" => "read" },
      paginated: %w[list_channels list_users get_channel_history]
    },
    "google-gemini-image" => {
      connectors: { "gemini" => { host: "generativelanguage.googleapis.com" } },
      effects: { "generate_image" => "write" },
      paginated: [],
      auth: "api_key_header"
    }
  }.freeze
  OAUTH_PACKAGES = PACKAGES.reject { |_slug, expected| expected[:auth] }.freeze

  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
  end

  def package(slug) = Templates::Package.from_directory(ROOT.join("templates", NAMESPACE, slug))

  def operations(slug) = package(slug).api_connectors.flat_map { |connector| connector["operations"] }

  test "the catalog directory holds exactly the first-wave packages" do
    assert_equal [ NAMESPACE, "aixle-pilots" ], ROOT.join("templates").children.select(&:directory?).map { |dir| dir.basename.to_s }.sort
    assert_equal PACKAGES.keys.sort, ROOT.join("templates", NAMESPACE).children.select(&:directory?).map { |dir| dir.basename.to_s }.sort
  end

  test "every package passes the templates repository's CI and the sync's checks" do
    root = Pathname(Dir.mktmpdir)
    FileUtils.mkdir_p(root.join("templates"))
    FileUtils.cp_r(ROOT.join("templates", NAMESPACE), root.join("templates", NAMESPACE))
    assert_empty Templates::RepositoryValidator.call(root: root, namespace: NAMESPACE)

    PACKAGES.each_key do |slug|
      pkg = package(slug)
      assert_equal [ NAMESPACE, slug, "api" ], [ pkg.namespace, pkg.slug, pkg.kind ]
      assert_empty Templates::Validator.new(pkg).errors, slug
      assert_empty Templates::DeclarativeCheck.errors(pkg), slug
    end
  ensure
    FileUtils.rm_rf(root)
  end

  test "every package passes the repository's CI with the namespace registered" do
    root = Pathname(Dir.mktmpdir)
    root.join("namespaces.yaml").write("- { name: #{NAMESPACE}, display_name: Aixle connectors, owners: [AixleHQ] }\n")
    FileUtils.mkdir_p(root.join("templates"))
    FileUtils.cp_r(ROOT.join("templates", NAMESPACE), root.join("templates", NAMESPACE))

    assert_empty Templates::RepositoryValidator.call(root: root)
  ensure
    FileUtils.rm_rf(root)
  end

  test "each OAuth connector calls only its provider's hosts and signs in with OAuth 2.0 through declared secrets" do
    OAUTH_PACKAGES.each do |slug, expected|
      pkg = package(slug)
      declared = pkg.secrets.pluck("name")
      found = pkg.api_connectors.to_h do |connector|
        config = connector["auth_config"]
        assert_equal [ "oauth2", "authorization_code" ], [ connector["auth_type"], config["flow"] ], slug
        assert_empty [ config["client_id_item"], config["client_secret_item"] ] - declared, slug
        hosts = { host: URI(connector["base_url"]).host, token: URI(config["token_url"]).host, authorize: URI(config["authorization_url"]).host }
        [ connector["key"], hosts ]
      end

      assert_equal expected[:connectors], found, slug
      assert_equal [ [] ], pkg.secrets.map { |secret| secret.keys - %w[name description prompt_at_install] }.uniq, slug
    end
  end

  test "Google packages ask for offline access so the connection can refresh" do
    OAUTH_PACKAGES.keys.grep(/\Agoogle-/).each do |slug|
      package(slug).api_connectors.each do |connector|
        assert_equal({ "access_type" => "offline", "prompt" => "consent" }, connector.dig("auth_config", "extra_authorize_params"), slug)
      end
    end
  end

  test "every package signs in the way its table row says, OAuth unless it names another" do
    PACKAGES.each do |slug, expected|
      assert_equal [ expected.fetch(:auth, "oauth2") ], package(slug).api_connectors.pluck("auth_type").uniq, slug
    end
  end

  test "the Gemini package signs in with an API key in x-goog-api-key, is rate limited and declares its image field" do
    pkg = package("google-gemini-image")
    connector = pkg.api_connectors.sole
    operation = connector["operations"].sole

    assert_equal PACKAGES.dig("google-gemini-image", :connectors, "gemini", :host), URI(connector["base_url"]).host
    assert_equal [ "api_key_header", { "config_item_name" => "GEMINI_API_KEY", "header_name" => "x-goog-api-key" } ], [ connector["auth_type"], connector["auth_config"] ]
    assert_equal [ "GEMINI_API_KEY" ], pkg.secrets.pluck("name")
    assert_includes pkg.secrets.sole["description"], "billing-enabled"
    assert_equal({ "requests" => 10, "per_seconds" => 60 }, connector["rate_limit"])
    assert_empty Packages::ResponseFileRules.errors(operation["response_files"])
    assert_equal [ %w[path body], %w[model] ], [ operation.dig("input_schema", "required"), operation.dig("input_schema", "properties", "path", "required") ]
    assert_equal [ "POST", "write", 4 ], operation.values_at("http_method", "effect", "cost_cents")
  end

  test "each provider's own conventions: LinkedIn's versioned headers, Slack's comma scopes and every API's cursor" do
    linkedin = package("linkedin").api_connectors.sole
    slack = package("slack").api_connectors.sole
    cursors = PACKAGES.keys.flat_map { |slug| operations(slug).select { |op| op["pagination"] } }
                      .to_h { |op| [ op["name"], op["pagination"].values_at("kind", "cursor_param", "next_cursor_path", "items_path") ] }

    assert_equal [ "X-Restli-Protocol-Version" ], linkedin["default_headers"].keys - [ "LinkedIn-Version" ]
    assert_equal "2.0.0", linkedin.dig("default_headers", "X-Restli-Protocol-Version")
    assert_match(/\A20\d{4}\z/, linkedin.dig("default_headers", "LinkedIn-Version"))
    assert_equal ",", slack.dig("auth_config", "scope_separator")
    assert_equal({ "list_files" => %w[cursor pageToken nextPageToken files],
                   "list_contacts" => %w[cursor after paging.next.after results], "list_deals" => %w[cursor after paging.next.after results],
                   "list_companies" => %w[cursor after paging.next.after results],
                   "list_channels" => %w[cursor cursor response_metadata.next_cursor channels],
                   "list_users" => %w[cursor cursor response_metadata.next_cursor members],
                   "get_channel_history" => %w[cursor cursor response_metadata.next_cursor messages] }, cursors)
  end

  test "a POST is never a read, and only GET reads paginate, by the pagination rules" do
    PACKAGES.each do |slug, expected|
      ops = operations(slug)

      assert_equal expected[:effects], ops.to_h { |op| [ op["name"], op["effect"] ] }, slug
      assert_equal expected[:paginated].sort, ops.select { |op| op.key?("pagination") }.pluck("name").sort, slug
      ops.each do |op|
        label = "#{slug} #{op['name']}"
        assert_not_equal "read", op["effect"], label if op["http_method"] != "GET"
        next unless op.key?("pagination")

        assert_equal [ "GET", "read" ], [ op["http_method"], op["effect"] ], label
        assert_empty Packages::PaginationRules.errors(op["pagination"], effect: op["effect"]), label
      end
    end
  end

  test "every operation has a block over it with the same effect, and every package says it is not verified" do
    PACKAGES.each_key do |slug|
      pkg = package(slug)
      blocks = pkg.modules.select { |entry| entry["kind"] == "block" }.map { |entry| pkg.module_manifest(entry) }
      by_operation = blocks.to_h { |block| [ block.uses["operation"], block ] }
      connector_of = pkg.api_connectors.flat_map { |connector| connector["operations"].map { |op| [ op["name"], connector["name"] ] } }.to_h

      assert_equal operations(slug).size, blocks.size, slug
      operations(slug).each do |op|
        block = by_operation.fetch(op["name"])
        assert_equal [ op["effect"], connector_of[op["name"]], "rest" ], [ block.effect, block.uses["connection"], block.uses["transport"] ], "#{slug} #{op['name']}"
      end
      [ pkg.readme, pkg.setup_markdown ].each { |text| assert_includes text, "Not verified against the live service", slug }
      assert_includes pkg.setup_markdown, "## To verify", slug
    end
  end

  test "each package installs for review: proposed, switched off and its OAuth connector (if any) not connected" do
    PACKAGES.each_key do |slug|
      project = create(:project, company: @company, owner: @user)
      version = record_version(package(slug))

      result = Templates::Installer.new(package_version: version, user: @user, target: { project: project }, idempotency_key: "first-wave-#{slug}").apply

      connectors = ApiConnector.for_project(project).to_a
      rows = [ *connectors, *connectors.flat_map(&:api_operations), *ModuleDefinition.for_project(project) ]
      assert_equal [ [ "package" ], [ false ], [ nil ] ], [ rows.map(&:origin).uniq, rows.map(&:enabled).uniq, rows.map(&:reviewed_at).uniq ], slug
      assert_equal operations(slug).size, ModuleDefinition.for_project(project).where(kind: "block").count, slug
      assert_empty OauthCredential.where(api_connector: connectors), slug
      assert_equal PACKAGES.dig(slug, :auth) ? [] : connectors.sort_by(&:name), Templates::PendingSetup.new(result.install, user: @user).call.connectors, slug
    end
    assert_equal 0, Audit.where(action: "authoring.approved").count
  end
end
