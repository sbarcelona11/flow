# frozen_string_literal: true

module Templates
  # Plain-hash views of catalog entries, plans and checklists, shared by the web
  # pages and the personal MCP so both describe a template the same way.
  module Presenter
    SECTION_LABELS = {
      "agents" => "agents", "skills" => "skills", "tools" => "tools", "mcp_servers" => "MCP servers",
      "assets" => "assets", "workflows" => "workflows", "triggers" => "triggers",
      "api_connectors" => "REST connectors", "modules" => "modules"
    }.freeze

    module_function

    # @param publishers [Hash{String => CatalogNamespace}] preloaded, to avoid a query per row
    def summary(template, publishers: nil)
      package = template.to_package
      return company_summary(template, package) if template.is_a?(PackageVersion) && template.private?

      publisher = publishers ? publishers[template.namespace] : template.publisher
      {
        identifier: template.identifier, namespace: template.namespace, slug: template.slug,
        publisher: publisher_view(publisher, template.namespace),
        trust: publisher&.verified ? "verified" : "community", source: "public", published_by: nil, path: nil,
        name: template.name, summary: template.summary, kind: template.kind,
        version: template.version, commit_sha: template.commit_sha, categories: template.categories,
        install_count: template.install_count, requires: requires(package), includes: includes(package)
      }
    end

    # A version of the company's own catalog: the "publisher" is the company, and the member who published it is named.
    def company_summary(version, package)
      {
        identifier: version.identifier, namespace: version.namespace, slug: version.slug,
        publisher: { name: version.namespace, display_name: version.company.name, url: nil, verified: false },
        trust: "company", source: "company", published_by: version.published_by&.name,
        path: Rails.application.routes.url_helpers.company_company_package_path(version.slug, company_slug: version.company.slug),
        name: version.name, summary: version.summary, kind: version.kind,
        version: version.version, commit_sha: nil, categories: [],
        install_count: version.install_count, requires: requires(package), includes: includes(package)
      }
    end

    def publisher_view(publisher, namespace)
      { name: namespace, display_name: publisher&.display_name || namespace, url: publisher&.url,
        verified: publisher&.verified || false }
    end

    def detail(template)
      package = template.to_package
      summary(template).merge(
        readme: template.readme, setup: template.setup_markdown,
        inputs: package.inputs.map { |i| i.slice("key", "label", "description", "type", "options", "default", "required") },
        contents: contents(package),
        board_columns: Array(package.board&.dig("columns")).pluck("name"),
        dependencies: package.dependencies.map { |dependency| dependency.slice(:ref, :digest, :source).compact },
        revoked: template.revoked?, revocation_reason: template.revocation_reason,
        runs_third_party_images: runs_third_party_images?(package)
      )
    end

    def runs_third_party_images?(package) = package.section("tools").any? { |t| t["docker_image"] }

    def requires(package)
      {
        integrations: Array(package.requires["integrations"]),
        repositories: Array(package.requires["repositories"]).map { |r| r.slice("key", "purpose") },
        secrets: package.secrets.map { |s| s.slice("name", "description", "prompt_at_install") }
      }
    end

    # Counts per section, for list rows.
    def includes(package)
      counts = SECTION_LABELS.keys.to_h { |section| [ section, package.section(section).size ] }
      counts["columns"] = Array(package.board&.dig("columns")).size
      counts["steps"] = package.section("workflows").sum { |w| w["steps"].size }
      counts.reject { |_, n| n.zero? }
    end

    # Names per section, for the detail page's "what gets created".
    def contents(package)
      {
        agents: package.section("agents").pluck("name"),
        skills: package.section("skills").map { |s| { name: Planner.skill_name(package, s), from_registry: s["registry"].present? } },
        tools: package.section("tools").map { |t| { name: t["platform"] || t["name"], platform: t["platform"].present?, image: t["docker_image"] } },
        mcp_servers: package.section("mcp_servers").map { |m| { name: m.dig("custom", "name") || m.dig("connector", "name") || m["internal"], connector: m["connector"].present?, built_in: m["internal"].present? } },
        assets: package.section("assets").pluck("name"),
        workflows: package.section("workflows").map { |w| { name: w["name"], steps: w["steps"].pluck("name") } },
        triggers: package.section("triggers").map { |t| t.slice("kind", "workflow", "column", "cron") },
        variables: package.variables.pluck("name"),
        api_connectors: package.api_connectors.map { |entry| api_connector(entry) },
        modules: package.modules.map { |entry| module_entry(package, entry) }
      }
    end

    # For the administrator reviewing a held version only: where each tool and MCP server really points. Never part of
    # `detail`, and headers and env are left out everywhere.
    def review_contents(package)
      base = contents(package)
      base.merge(
        tools: base[:tools].zip(package.section("tools")).map { |tool, entry| tool.merge(command: entry["command"]) },
        mcp_servers: base[:mcp_servers].zip(package.section("mcp_servers")).map { |server, entry| server.merge(review_target(package, entry)) }
      )
    end

    def review_target(package, entry)
      custom = entry["custom"]
      return { target: [ custom["transport"], custom["url"], custom["command"], *Array(custom["args"]) ].compact_blank.join(" ") } if custom
      return {} unless entry["connector"]

      connector = entry["connector"]
      target = DeclarativeCheck.resolve_target(package, connector)
      values = connector["values"].to_h.map { |key, value| "#{key}=#{value}" }.join(", ")
      return { target: "connector target #{connector['target']} unresolvable", values: values } unless target

      { target: [ target["kind"], target["transport"], target["url"] ].compact_blank.join(" "), values: values }
    end

    def api_connector(entry)
      base = URI.parse(entry["base_url"].to_s)
      { name: entry["name"], host: base.host.to_s.downcase, auth_type: entry["auth_type"],
        operations: Array(entry["operations"]).map do |operation|
          { label: "#{operation['http_method']} #{base.path.to_s.delete_suffix('/')}#{operation['path']}",
            effect: operation["effect"], cost_cents: operation["cost_cents"] }
        end }
    rescue URI::InvalidURIError
      { name: entry["name"], host: "", auth_type: entry["auth_type"], operations: [] }
    end

    def module_entry(package, entry)
      manifest = package.module_manifest(entry)
      { ref: entry["ref"], kind: entry["kind"], label: manifest.label, effect: manifest.kind == "block" ? manifest.effect : nil,
        composite: manifest.executor == "composite" }
    rescue Modules::Manifest::Invalid
      { ref: entry["ref"], kind: entry["kind"], label: entry["ref"], effect: nil, composite: false }
    end

    def plan(plan)
      {
        template: { identifier: plan.catalog_template.identifier, version: plan.catalog_template.version,
                    commit_sha: plan.catalog_template.commit_sha },
        target: plan.target_kind, project_id: plan.project&.id, project_name: plan.project&.name || plan.project_name,
        company_id: plan.company.id, digest: plan.digest, resolved: plan.resolved?,
        items: plan.items.map(&:to_h), conflicts: plan.conflicts.map(&:to_h),
        board_action: plan.board_action, warnings: plan.warnings, errors: plan.errors,
        checklist: plan.checklist.map { |item| item.slice(:kind, :ref, :detail) },
        permissions: plan.permissions&.to_h, dependencies: dependencies(plan), servers: plan.servers
      }
    end

    # The packages installed with this one (exact version and digest) and the ones already in the project that it reuses.
    def dependencies(plan)
      return [] unless plan.root_version

      installed = plan.permissions.packages.select { |row| row[:dependency] }.map { |row| row.merge(action: "install") }
      reused = plan.reused.values.map do |install|
        version = install.package_version
        { ref: version.ref, digest: version.package_digest, trust: Packages::Permissions.trust(version),
          publisher: Packages::Permissions.publisher(version), dependency: true, action: "reuse" }
      end
      installed + reused.sort_by { |row| row[:ref] }
    end

    def setup_item(item)
      { id: item.id, kind: item.kind, ref: item.ref, status: item.status, detail: item.detail.except("attach_to"),
        label: setup_label(item) }
    end

    def setup_label(item)
      detail = item.detail
      case item.kind
      when "secret" then "Add the secret #{detail['name']}"
      when "integration"
        if detail["provider"] == Trackers::CAPABILITY
          "Connect a task tracker (Jira or Azure DevOps)"
        elsif detail["provider"] == Chat::CAPABILITY
          "Connect Slack or Microsoft Teams"
        else
          "Connect #{Chat.provider(detail['provider'])&.label || detail['provider'].to_s.titleize}"
        end
      when "repository" then "Attach a repository (#{detail['key']})"
      when "oauth" then "Sign in to #{detail['name']}"
      when "review" then "Approve the MCP server #{detail['name']}"
      when "probe" then "Could not reach #{detail['name']}"
      when "trigger" then "Activate the #{detail['kind']} trigger of #{detail['workflow_name'] || detail['workflow']}"
      when "board" then "Board changes were skipped"
      when "reviewers" then "Choose reviewers for #{detail['step_name']} (#{detail['label']})"
      when "connect" then "Connect #{detail['name']}"
      else item.ref
      end
    end
  end
end
