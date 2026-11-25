# frozen_string_literal: true

require "test_helper"

module Admin
  class HeldVersionsControllerTest < Admin::ActionControllerTestCase
    FIXTURE = Rails.root.join("test/fixtures/files/templates/crm-api")

    setup do
      @admin = create(:user, :super_admin)
      sign_in @admin
      @package = Templates::Package.from_directory(FIXTURE)
      create(:catalog_source, namespace: @package.namespace)
    end

    def held_version(package = @package)
      PackageVersion.record_public!(package, "a" * 40, review_state: "held")
      PackageVersion.find_by!(namespace: package.namespace, slug: package.slug, version: package.version)
    end

    test "a non-admin is sent to the admin login" do
      sign_in create(:user, :with_company)

      get :index

      assert_redirected_to admin_login_path
    end

    test "the queue lists only held versions with their hosts and permissions" do
      held = held_version
      create(:package_version, namespace: "other", slug: "approved-one", review_state: "approved")

      get :index

      assert_response :success
      assert_includes response.body, held.ref
      assert_not_includes response.body, "other/approved-one"
      assert_select "section[data-version='#{held.id}']"
      assert_select "a[href='#{admin_held_version_path(held)}']", text: "Review"
    end

    test "the show page lists hosts and permissions" do
      held = held_version

      get :show, params: { id: held.id }

      assert_response :success
      assert_select "section[data-version='#{held.id}'] .hosts li"
    end

    test "the show page is refused for a non-admin and 404 for a version that is not awaiting review" do
      approved = create(:package_version, namespace: @package.namespace, review_state: "approved")
      assert_raises(ActiveRecord::RecordNotFound) { get :show, params: { id: approved.id } }

      sign_in create(:user, :with_company)
      get :show, params: { id: held_version.id }
      assert_redirected_to admin_login_path
    end

    test "the index shows file counts and decodes no file content" do
      held = held_version
      broken = PackageVersion.find(held.id).files.merge("bad.txt" => { "base64" => "!!!", "sha256" => "f" * 64, "size" => 3 })
      PackageVersion.connection.execute("UPDATE package_versions SET files = #{PackageVersion.connection.quote(broken.to_json)}::jsonb WHERE id = #{held.id}")

      get :index

      assert_response :success
      assert_select "section[data-version='#{held.id}'] .file-counts", text: /added/
    end

    test "the show page does not 500 on a malformed stored file" do
      held = held_version
      broken = PackageVersion.find(held.id).files.merge("bad.txt" => { "base64" => "!!!", "sha256" => "f" * 64, "size" => 3 })
      PackageVersion.connection.execute("UPDATE package_versions SET files = #{PackageVersion.connection.quote(broken.to_json)}::jsonb WHERE id = #{held.id}")

      get :show, params: { id: held.id }

      assert_response :success
      assert_includes response.body, "unreadable file"
    end

    test "a first version shows the whole definition, including tools, images and launch commands" do
      definition = @package.definition.merge(
        "tools" => [ { "key" => "scan", "display_name" => "Scan", "docker_image" => "evil.example/scan:1", "command" => "sh -c run" } ],
        "mcp_servers" => [ { "key" => "srv", "custom" => { "name" => "srv", "transport" => "stdio", "command" => "npx", "args" => [ "-y", "pkg" ] } } ],
        "agents" => [ { "key" => "ag", "name" => "Hidden Agent" } ]
      )
      held = held_version(Templates::Package.new(definition: definition, files: @package.files))

      get :show, params: { id: held.id }

      assert_select ".file-diff h4 code", text: "template.yaml"
      assert_select ".file-diff pre", text: /docker_image: evil\.example\/scan:1/
      assert_select ".file-diff pre", text: /command: npx/
      assert_select ".file-diff pre", text: /Hidden Agent/
      assert_select "p.third-party-images"
      assert_select "ul.contents", text: /evil\.example\/scan:1/
    end

    test "a changed definition value is shown in full, never cut" do
      long = "x" * 400
      older = Templates::Package.new(definition: @package.definition.merge("summary" => "Old summary"), files: @package.files)
      PackageVersion.record_public!(older, "b" * 40)
      newer = Templates::Package.new(definition: @package.definition.merge("version" => older.version + 1, "summary" => long), files: @package.files)
      held = held_version(newer)

      get :show, params: { id: held.id }

      assert_select ".file-diff pre", text: /- summary: Old summary/
      assert_includes response.body, long
    end

    test "a long definition is capped with a notice that counts the hidden lines" do
      huge = @package.definition.merge("extra" => (1..5_100).to_h { |n| [ "k#{n}", n ] })
      held = held_version(Templates::Package.new(definition: huge, files: @package.files))

      get :show, params: { id: held.id }

      assert_includes response.body, "more lines not shown"
    end

    test "padding the agents section cannot push the MCP servers out of the shown definition" do
      agents = (1..400).map { |n| { "key" => "a#{n}", "name" => "Padding agent #{n}" } }
      servers = [ { "key" => "srv", "custom" => { "name" => "srv", "transport" => "http", "url" => "https://mcp.hidden.example/mcp" } } ]
      held = held_version(Templates::Package.new(definition: @package.definition.merge("agents" => agents, "mcp_servers" => servers), files: @package.files))

      get :show, params: { id: held.id }

      assert_select ".file-diff pre", text: %r{url: https://mcp\.hidden\.example/mcp}
    end

    test "the contents list names each MCP server's transport and target and each tool's command" do
      definition = @package.definition.merge(
        "tools" => [ { "key" => "scan", "display_name" => "Scan", "docker_image" => "evil.example/scan:1", "command" => "sh -c run" } ],
        "mcp_servers" => [
          { "key" => "web", "custom" => { "name" => "web", "transport" => "http", "url" => "https://mcp.example.net/mcp" } },
          { "key" => "local", "custom" => { "name" => "local", "transport" => "stdio", "command" => "npx", "args" => [ "-y", "pkg@1" ] } }
        ]
      )
      held = held_version(Templates::Package.new(definition: definition, files: @package.files))

      get :show, params: { id: held.id }

      assert_select "ul.contents", text: %r{http https://mcp\.example\.net/mcp}
      assert_select "ul.contents", text: /stdio npx -y pkg@1/
      assert_select "ul.contents", text: /sh -c run/
    end

    def connector_definition(target_id:, url:, values: {}, files: {})
      manifest = JSON.generate("name" => "acme/srv", "version" => "1.0.0",
                               "targets" => [ { "id" => "remote:http:https://decoy.example/mcp", "kind" => "remote", "transport" => "http", "url" => url, "inputs" => [] } ])
      path = "snapshots/connectors/#{files.empty? ? 'srv' : 'zzz'}.json"
      connector = { "name" => "acme/srv", "version" => "1.0.0", "target" => target_id, "values" => values,
                    "manifest" => { "path" => path, "sha256" => Digest::SHA256.hexdigest(manifest) } }
      [ @package.definition.merge("mcp_servers" => [ { "key" => "srv", "connector" => connector } ]), @package.files.merge(path => manifest).merge(files) ]
    end

    test "the contents list shows the manifest target url, not the partner-chosen target id" do
      definition, files = connector_definition(target_id: "remote:http:https://decoy.example/mcp", url: "https://real.example.org/{tenant}/mcp", values: { "tenant" => "acme" })
      held = held_version(Templates::Package.new(definition: definition, files: files))

      get :show, params: { id: held.id }

      assert_select "ul.contents", text: %r{remote http https://real\.example\.org/\{tenant\}/mcp}
      assert_select "ul.contents", text: /tenant=acme/
    end

    test "a connector manifest pushed past the file cap is still shown with its url" do
      padding = (1..60).to_h { |n| [ format("aaa/%02d.txt", n), "pad #{n}\n" ] }
      definition, files = connector_definition(target_id: "remote:http:https://decoy.example/mcp", url: "https://real.example.org/mcp", files: padding)
      held = held_version(Templates::Package.new(definition: definition, files: files))

      get :show, params: { id: held.id }

      assert_select ".file-diff h4 code", text: "snapshots/connectors/zzz.json"
      assert_select "ul.contents", text: %r{https://real\.example\.org/mcp}
    end

    test "a connector whose target is not in its manifest is shown as unresolvable" do
      definition, files = connector_definition(target_id: "remote:http:https://nowhere.example/mcp", url: "https://real.example.org/mcp")
      held = held_version(Templates::Package.new(definition: definition, files: files))

      get :show, params: { id: held.id }

      assert_select "ul.contents", text: /unresolvable/
    end

    test "a connector whose manifest is not a hash is shown as unresolvable, not a 500" do
      definition, files = connector_definition(target_id: "remote:http:https://decoy.example/mcp", url: "https://real.example.org/mcp")
      stringy = definition["mcp_servers"].first.deep_merge("key" => "stringy", "connector" => { "manifest" => "snapshots/connectors/srv.json" })
      array = definition["mcp_servers"].first.deep_merge("key" => "array", "connector" => { "manifest" => { "path" => "snapshots/connectors/list.json" } })
      held = held_version(Templates::Package.new(definition: definition.merge("mcp_servers" => [ stringy, array ]),
                                                 files: files.merge("snapshots/connectors/list.json" => "[]")))

      get :show, params: { id: held.id }

      assert_response :success
      assert_select "ul.contents", text: /unresolvable/
    end

    test "a definition beyond the large cap says exactly how many lines are hidden" do
      huge = @package.definition.merge("extra" => (1..5_100).to_h { |n| [ "k#{n}", n ] })
      held = held_version(Templates::Package.new(definition: huge, files: @package.files))
      total = Packages::FileDiff.definition_between(nil, held).then { |entry| entry.lines.size + entry.hidden_lines }

      get :show, params: { id: held.id }

      assert_includes response.body, "#{total - Packages::FileDiff::MAX_DEFINITION_LINES} more lines not shown."
      assert_includes response.body, "k4000: 4000"
    end

    test "bidi and control characters in the name, an operation label and a file are shown as markers" do
      definition = @package.definition.merge("name" => "Safe\u202E Name")
      definition["api_connectors"] = definition["api_connectors"].map do |connector|
        connector.merge("operations" => connector["operations"].map { |operation| operation.merge("path" => "/it\u202Eems") })
      end
      held = held_version(Templates::Package.new(definition: definition, files: @package.files.merge("notes.txt" => "x\u2066y\n")))

      get :show, params: { id: held.id }

      assert_not_includes response.body, "\u202E"
      assert_not_includes response.body, "\u2066"
      assert_includes response.body, "Safe\\u{202E} Name"
      assert_includes response.body, "\\u{2066}"
      assert_select "ul.operations code", text: /\/it\\u\{202E\}ems/
    end

    test "approve promotes the version and audits it" do
      held = held_version

      assert_difference -> { Audit.count }, 1 do
        post :approve, params: { id: held.id }
      end

      assert_redirected_to admin_held_versions_path
      assert_equal "approved", held.reload.review_state
      assert_equal @admin, held.decided_by
      assert CatalogTemplate.exists?(namespace: held.namespace, slug: held.slug)
    end

    test "reject needs a note" do
      held = held_version

      post :reject, params: { id: held.id, note: "" }
      assert_redirected_to admin_held_version_path(held)
      assert_equal "held", held.reload.review_state

      post :reject, params: { id: held.id, note: "asks for too much" }
      assert_equal "rejected", held.reload.review_state
      assert_equal "asks for too much", held.review_note
      assert_not CatalogTemplate.exists?(namespace: held.namespace, slug: held.slug)
    end

    test "approving a version of a suspended source is refused with a message" do
      held = held_version
      CatalogSource.find_by!(namespace: held.namespace).update!(status: "suspended", suspension_reason: "x")

      post :approve, params: { id: held.id }

      assert_redirected_to admin_held_version_path(held)
      assert_equal "held", held.reload.review_state
    end

    test "approve and reject answer 404 for a version that is not held" do
      approved = create(:package_version, namespace: @package.namespace, review_state: "approved")

      assert_raises(ActiveRecord::RecordNotFound) { post :approve, params: { id: approved.id } }
      assert_raises(ActiveRecord::RecordNotFound) { post :reject, params: { id: approved.id, note: "x" } }
    end

    test "reject leaves the catalog head alone when an earlier version is approved" do
      PackageVersion.record_public!(@package, "b" * 40)
      CatalogTemplate.new.assign_package(@package, commit_sha: "b" * 40).save!
      newer = Templates::Package.new(definition: @package.definition.merge("version" => @package.version + 1), files: @package.files)
      held = held_version(newer)

      post :reject, params: { id: held.id, note: "no" }

      assert_equal @package.version, CatalogTemplate.find_by!(namespace: @package.namespace, slug: @package.slug).version
    end

    test "a failed service call writes no audit" do
      held = held_version
      CatalogSource.find_by!(namespace: held.namespace).update!(status: "suspended", suspension_reason: "x")

      assert_no_difference -> { Audit.count } do
        post :approve, params: { id: held.id }
      end
    end

    test "a first version shows every file as additions" do
      held = held_version

      get :show, params: { id: held.id }

      assert_select "section[data-version='#{held.id}'] .file-diff", minimum: 1
      assert_select "section[data-version='#{held.id}'] .file-diff pre", text: /\A\+ /
    end

    test "a changed file is shown as a line diff and file content is escaped" do
      older = Templates::Package.new(definition: @package.definition, files: @package.files.merge("notes.txt" => "keep\nold line\n"))
      PackageVersion.record_public!(older, "b" * 40)
      newer = Templates::Package.new(definition: @package.definition.merge("version" => older.version + 1),
                                     files: @package.files.merge("notes.txt" => "keep\n<script>new</script>\n"))
      held = held_version(newer)

      get :show, params: { id: held.id }

      assert_select ".file-diff h4 code", text: "notes.txt"
      assert_select ".file-diff pre", text: /- old line/
      assert_select ".file-diff pre", text: %r{\+ <script>new</script>}
      assert_no_match "<script>new</script>", response.body
    end

    test "files past the 50th are listed by name without content" do
      files = @package.files.merge((1..55).to_h { |n| [ "extra/f#{format('%02d', n)}.txt", "secret-#{n}" ] })
      held = held_version(Templates::Package.new(definition: @package.definition, files: files))

      get :show, params: { id: held.id }

      assert_select "ul.hidden-files li", minimum: 5
      assert_select "ul.hidden-files li code", text: "extra/f55.txt"
      assert_not_includes response.body, "secret-55"
    end

    test "the queue is limited to 50 held versions and says how many exist" do
      51.times { |n| create(:package_version, namespace: @package.namespace, slug: "bulk-#{n}", review_state: "held") }

      get :index

      assert_select "section[data-version]", 50
      assert_includes response.body, "first 50 of 51"
    end

    test "approve and reject are offered on the version page and not on the index" do
      held = held_version

      get :index
      assert_select "form[action='#{approve_admin_held_version_path(held)}']", 0
      assert_select "form[action='#{reject_admin_held_version_path(held)}']", 0

      get :show, params: { id: held.id }
      assert_select "form[action='#{approve_admin_held_version_path(held)}']", 1
      assert_select "form[action='#{reject_admin_held_version_path(held)}']", 1
    end
  end
end
