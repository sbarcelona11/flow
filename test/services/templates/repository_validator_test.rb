# frozen_string_literal: true

require "test_helper"

class Templates::RepositoryValidatorTest < ActiveSupport::TestCase
  FIXTURE = Rails.root.join("test/fixtures/files/templates/dev-team-sdlc")
  NAMESPACES = "- { name: acme, display_name: Acme Corp, owners: [acme-bot] }\n"

  setup do
    @root = Pathname(Dir.mktmpdir)
    @base = Pathname(Dir.mktmpdir)
  end

  teardown do
    FileUtils.rm_rf([ @root, @base ])
  end

  def checkout(root, namespaces: NAMESPACES, slug: "dev-team-sdlc")
    root.join("namespaces.yaml").write(namespaces)
    target = root.join("templates", "acme", slug)
    FileUtils.mkdir_p(target.dirname)
    FileUtils.cp_r(FIXTURE, target)
    target
  end

  def validate(**options) = Templates::RepositoryValidator.call(root: @root, **options)

  test "a valid checkout has no errors" do
    checkout(@root)

    assert_empty validate
  end

  test "a template under an unregistered namespace is refused" do
    checkout(@root, namespaces: "[]")

    assert_includes validate["acme/dev-team-sdlc"], "namespace acme is not registered in namespaces.yaml"
  end

  test "the directory must be namespace/slug" do
    checkout(@root, slug: "renamed")

    assert_includes validate["acme/renamed"], 'directory does not match namespace/slug "acme/dev-team-sdlc"'
  end

  test "a template outside any namespace is pointed at the new layout" do
    checkout(@root)
    FileUtils.cp_r(FIXTURE, @root.join("templates/loose"))

    assert(validate["namespaces.yaml"].any? { |e| e.include?("templates/loose is a template outside a namespace") })
  end

  test "a template with requirements must explain them in SETUP.md" do
    checkout(@root).join("SETUP.md").delete

    assert_includes validate["acme/dev-team-sdlc"], "SETUP.md is required when the template has requirements"
  end

  test "a changed template must increase its version over the base branch" do
    checkout(@base)
    changed = checkout(@root)
    changed.join("README.md").write("# Dev team SDLC\n\nNow with more.\n")

    assert_match(/version is still 3/, validate(base_root: @base)["acme/dev-team-sdlc"].join)

    changed.join("template.yaml").write(changed.join("template.yaml").read.sub("version: 3", "version: 4"))
    assert_empty validate(base_root: @base)
  end

  test "only an owner of the namespace may change its templates" do
    checkout(@base)
    changed = checkout(@root)
    changed.join("template.yaml").write(changed.join("template.yaml").read.sub("version: 3", "version: 4"))

    assert_empty validate(base_root: @base, author: "acme-bot")
    assert_includes validate(base_root: @base, author: "mallory")["acme/dev-team-sdlc"],
                    "mallory is not an owner of the acme namespace (namespaces.yaml)"
    assert_empty validate(base_root: @base, author: "mallory", author_is_maintainer: true)
  end

  test "a pull request cannot make its author an owner of an existing namespace" do
    checkout(@base)
    changed = checkout(@root, namespaces: "- { name: acme, owners: [acme-bot, mallory] }\n")
    changed.join("template.yaml").write(changed.join("template.yaml").read.sub("version: 3", "version: 4"))

    assert_includes validate(base_root: @base, author: "mallory")["acme/dev-team-sdlc"],
                    "mallory is not an owner of the acme namespace (namespaces.yaml)"
  end

  test "a new namespace is owned by whoever the pull request lists" do
    @base.join("namespaces.yaml").write("[]")
    checkout(@root)

    assert_empty validate(base_root: @base, author: "acme-bot")
  end

  test "an unchanged template needs no ownership" do
    checkout(@base)
    checkout(@root)

    assert_empty validate(base_root: @base, author: "someone-else")
  end

  def checkout_package(name, slug)
    target = @root.join("templates", "acme", slug)
    FileUtils.mkdir_p(target.dirname)
    FileUtils.cp_r(Rails.root.join("test/fixtures/files/templates", name), target)
    @root.join("namespaces.yaml").write(NAMESPACES)
    target
  end

  def with_api_version(version)
    api = @root.join("templates/acme/acme-api")
    api.join("template.yaml").write(api.join("template.yaml").read.sub(/^version: 1$/, "version: #{version}"))
  end

  test "a dependency that is in the tree at that version and digest is accepted" do
    checkout_package("acme-api", "acme-api")
    checkout_package("acme-report", "acme-report")

    assert_empty validate
  end

  test "a dependency that is missing from the tree is an error" do
    checkout_package("acme-report", "acme-report")

    assert_includes validate["acme/acme-report"], "requires.packages: acme/acme-api@1 is not in this repository"
  end

  test "a dependency pinned to a digest the tree does not have is an error" do
    checkout_package("acme-api", "acme-api")
    api = @root.join("templates/acme/acme-api")
    api.join("README.md").write("# Changed\n")
    checkout_package("acme-report", "acme-report")

    assert(validate["acme/acme-report"].any? { |e| e.start_with?("requires.packages: acme/acme-api@1 has a different digest") })
  end

  test "a dependency pinned to a version the tree has not reached is an error" do
    checkout_package("acme-api", "acme-api")
    checkout_package("acme-report", "acme-report")
    report = @root.join("templates/acme/acme-report/template.yaml")
    report.write(report.read.sub("acme-api@1", "acme-api@2"))

    assert(validate["acme/acme-report"].any? { |e| e.include?("acme/acme-api@2 is newer than the repository's version 1") })
  end

  test "a dependency pinned to an older version than the tree's head is a warning, not an error" do
    checkout_package("acme-api", "acme-api")
    checkout_package("acme-report", "acme-report")
    with_api_version(3)
    validator = Templates::RepositoryValidator.new(root: @root)

    assert_empty validator.call
    assert_equal [ "depends on acme/acme-api@1; the repository has 3" ], validator.warnings["acme/acme-report"]
  end

  test "a public package that depends on a company package is an error" do
    checkout_package("acme-api", "acme-api")
    checkout_package("acme-report", "acme-report")
    report = @root.join("templates/acme/acme-report/template.yaml")
    report.write(report.read.sub("      digest:", "      source: company\n      digest:"))

    assert(validate["acme/acme-report"].any? { |e| e.include?("a public package can't depend on a company's private one") || e.include?("comes from a company catalog") })
  end

  def partner_checkout(root = @root, namespace: "acme", slug: "dev-team-sdlc", declarative: true)
    target = root.join("templates", namespace, slug)
    FileUtils.mkdir_p(target.dirname)
    FileUtils.cp_r(FIXTURE, target)
    make_declarative(target) if declarative
    target
  end

  def make_declarative(target)
    definition = target.join("template.yaml")
    definition.write(definition.read.sub(/  - key: run_tests\n(?:    .*\n)+?(?=  - key: board_comment)/, "  - key: run_tests\n    platform: board_add_comment\n"))
  end

  def partner_validate(**options) = Templates::RepositoryValidator.call(root: @root, namespace: "acme", **options)

  test "a partner checkout needs no namespaces.yaml" do
    partner_checkout

    assert_empty partner_validate
  end

  test "a partner checkout reports a namespaces.yaml as ignored, not as an error" do
    partner_checkout
    @root.join("namespaces.yaml").write("- { name: other, verified: true, owners: [mallory] }\n")
    validator = Templates::RepositoryValidator.new(root: @root, namespace: "acme")

    assert_empty validator.call
    assert(validator.warnings["namespaces.yaml"].any? { |note| note.include?("ignored") })
  end

  test "a partner checkout refuses a package under another namespace" do
    partner_checkout
    partner_checkout(namespace: "other")

    assert_includes partner_validate["other/dev-team-sdlc"], "namespace other is not this repository's namespace acme"
  end

  test "a partner package may not ship a container tool" do
    partner_checkout(declarative: false)

    assert_match(/tools\.run_tests: a partner package can't ship a container tool/, partner_validate["acme/dev-team-sdlc"].join)
  end

  test "a partner package may not ship an MCP server that launches a command" do
    target = partner_checkout
    definition = target.join("template.yaml")
    definition.write(definition.read.sub("transport: http\n      url: https://mcp.sentry.dev/mcp", "transport: stdio\n      command: npx\n      args: [-y, sentry-mcp]"))

    assert_match(/mcp_servers\.sentry: a partner package can't ship an MCP server that launches a command/, partner_validate["acme/dev-team-sdlc"].join)
  end

  test "a partner package may not install a connector package target" do
    target = partner_checkout
    manifest = target.join("snapshots/connectors/remote.json")
    data = JSON.parse(manifest.read)
    data["targets"] << { "id" => "package:npm:x", "kind" => "package", "transport" => "stdio", "runtime" => "npx", "identifier" => "x",
                         "version" => "1.0.0", "version_pinned" => true, "supported" => true, "inputs" => [] }
    manifest.write(JSON.generate(data))
    definition = target.join("template.yaml")
    definition.write(definition.read.sub("remote:http:https://mcp.linear.app/mcp", "package:npm:x")
                                    .sub(/sha256: 353377b9\w+/, "sha256: #{Digest::SHA256.hexdigest(manifest.read)}"))

    assert_match(/mcp_servers\.linear: .*connector.*launches a command/, partner_validate["acme/dev-team-sdlc"].join)
  end

  test "the repository's own namespaces may still ship container tools" do
    checkout(@root)

    assert_empty validate
  end

  test "a partner checkout skips author ownership checks" do
    partner_checkout

    assert_empty partner_validate(author: "mallory")
  end

  test "a partner checkout still refuses a changed template at the same version" do
    partner_checkout(@base)
    partner_checkout.join("README.md").write("# Changed\n")

    assert_match(/version is still 3/, partner_validate(base_root: @base)["acme/dev-team-sdlc"].join)
  end

  test "a partner package larger than the sync accepts is an error" do
    partner_checkout.join("big.bin").binwrite("0" * (Templates::CatalogSync::MAX_TEMPLATE_BYTES + 1))

    assert_includes partner_validate["acme/dev-team-sdlc"], "larger than #{Templates::CatalogSync::MAX_TEMPLATE_BYTES} bytes"
  end

  test "a partner repository over the package cap is an error" do
    cap = Templates::CatalogSync::MAX_SOURCE_PACKAGES
    (cap + 1).times { |n| FileUtils.mkdir_p(@root.join("templates/acme/p#{n}")) }

    assert_includes partner_validate["templates"],
                    "the repository holds #{cap + 1} packages; a source may hold at most #{cap}"
  end

  test "a partner dependency on another namespace is a warning, decided by the sync" do
    checkout_package("acme-report", "acme-report")
    report = @root.join("templates/acme/acme-report/template.yaml")
    report.write(report.read.sub('ref: "acme/acme-api@1"', 'ref: "other/acme-api@1"'))
    validator = Templates::RepositoryValidator.new(root: @root, namespace: "acme")

    assert(validator.call["acme/acme-report"].none? { |e| e.include?("is not in this repository") })
    assert(validator.warnings["acme/acme-report"].any? { |note| note.include?("other/acme-api@1") })
  end

  def warnings_for(target, instructions)
    path = target.join("template.yaml")
    path.write(path.read.sub("instructions: Implement the design and open a pull request.", "instructions: #{instructions.inspect}"))
    Templates::RepositoryValidator.new(root: @root).warnings
  end

  test "a step that names a platform tool it does not list gets a warning" do
    target = checkout(@root)

    warnings = warnings_for(target, "Implement it, then call board_move_task.")

    assert_equal [ "workflow delivery step implement names board_move_task but does not list it in tools" ],
                 warnings["acme/dev-team-sdlc"]
    assert_empty validate, "a warning is not an error"
  end

  test "a step that names only the tools it lists gets no warning" do
    target = checkout(@root)

    assert_empty warnings_for(target, "Implement it, then call run_tests.")
    assert_empty Templates::RepositoryValidator.new(root: @root).warnings
  end

  test "a {{tool:key}} reference to an unlisted tool gets a warning" do
    target = checkout(@root)

    warnings = warnings_for(target, "Use {{tool:board_comment}} to report.")

    assert_equal [ "workflow delivery step implement names board_add_comment but does not list it in tools" ],
                 warnings["acme/dev-team-sdlc"]
  end

  test "a mixed-case {{tool:KEY}} reference to an unlisted tool gets a warning" do
    target = checkout(@root)

    warnings = warnings_for(target, "Use {{TOOL:Board_Comment}} to report.")

    assert_equal [ "workflow delivery step implement names board_add_comment but does not list it in tools" ],
                 warnings["acme/dev-team-sdlc"]
  end

  test "a tool named only in an agent's communication_style gets a warning" do
    target = checkout(@root)
    path = target.join("template.yaml")
    path.write(path.read.sub("    persona: Designs systems and writes clear notes.\n",
                             "    persona: Designs systems and writes clear notes.\n    communication_style: Always finish by calling board_move_task.\n"))

    warnings = Templates::RepositoryValidator.new(root: @root).warnings

    assert_includes warnings["acme/dev-team-sdlc"],
                    "workflow delivery step implement names board_move_task but does not list it in tools"
  end

  test "warnings skip a directory without template.yaml and call still reports it" do
    checkout(@root).join("template.yaml").delete

    validator = Templates::RepositoryValidator.new(root: @root)

    assert_empty validator.warnings
    assert_includes validator.call["acme/dev-team-sdlc"], "template.yaml is missing"
  end

  test "warnings skip a schema-invalid package and call still reports it" do
    target = checkout(@root)
    path = target.join("template.yaml")
    path.write(path.read.sub("instructions: Implement the design and open a pull request.",
                             "instructions: Call board_move_task.\n        depends_on: [missing_step]"))

    validator = Templates::RepositoryValidator.new(root: @root)

    assert_empty validator.warnings
    assert_not_empty validator.call["acme/dev-team-sdlc"]
  end
end
