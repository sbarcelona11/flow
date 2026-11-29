# frozen_string_literal: true

module Packages
  class Upgrader
    # Compares the installed rows with the target version and fills the plan: per connector what changes in place, which
    # secret would go where, the operations added, removed, renamed or changed, the modules added next to the old ones
    # with their port diff, the steps any of it touches, and what blocks the upgrade or needs the person's attention.
    class PlanBuilder
      def initialize(upgrader, plan, old_package, blockers, callouts)
        @upgrader = upgrader
        @plan = plan
        @project = upgrader.project
        @install = plan.install
        @package = plan.package
        @old_package = old_package
        @blockers = blockers
        @callouts = callouts
      end

      def call
        @new_entries = @package.api_connectors.index_by { |entry| entry["key"] }
        @old_entries = @old_package.api_connectors.index_by { |entry| entry["key"] }
        @installed = @upgrader.installed_connectors.index_by(&:package_key)
        @taken_names = ApiConnector.for_project(@project).pluck(:name).to_set
        @known_hosts = Permissions.known_hosts(@project)
        @changed_connector_ids = []
        (@new_entries.keys + @old_entries.keys + @installed.keys).uniq.each { |key| plan_connector(key) }
        plan_modules
        in_flight_blockers
        dependents
      end

      private

      def line(text) = Authoring::ToolText.line(text, max: 120)

      def callout(kind, message) = @callouts << { kind: kind, message: message }

      # ---- steps that use what changes ---------------------------------------

      def action_steps
        @action_steps ||= Step.not_deleted.where(kind: "action", workflow: Workflow.for_project(@project).active)
                              .includes(:workflow).to_a
      end

      def composite_steps
        @composite_steps ||= Step.not_deleted.where(workflow: Workflow.for_project(@project).active).where.not(composite: nil)
                                 .includes(:workflow).to_a
      end

      def steps_on_operation(operation)
        action_steps.select { |step| step.kind_config.to_h["api_operation_id"] == operation.id }
      end

      def step_label(step) = "#{line(step.workflow.name)} / #{line(step.name)}"

      # ---- connectors ----------------------------------------------------------

      def plan_connector(key)
        entry = @new_entries[key]
        installed = @installed[key]
        if entry && installed then update_connector(key, entry, installed)
        elsif entry && @old_entries[key]
          @blockers << "#{line(entry['name'])} from version #{@install.version} was rejected or archived in this project; uninstall the package and install version #{@plan.to.version}"
        elsif entry then create_connector(key, entry)
        elsif installed then remove_connector(key, installed)
        end
      end

      def update_connector(key, entry, installed)
        old = @old_entries[key]
        local_edits(installed, old)
        host_from = destination(installed.base_url)
        host_to = destination(entry["base_url"])
        changes = []
        if host_from != host_to
          changes << "Calls #{host_to} instead of #{host_from}"
          callout("host_changed", "#{line(installed.name)} calls #{host_to} instead of #{host_from}")
        elsif installed.base_url != normalized_url(entry["base_url"])
          changes << "Base URL #{installed.base_url} becomes #{normalized_url(entry['base_url'])}"
        end
        if installed.auth_type != entry["auth_type"]
          changes << "Signs in with #{entry['auth_type']} instead of #{installed.auth_type}"
          callout("auth_changed", "#{line(installed.name)} signs in with #{entry['auth_type']} instead of #{installed.auth_type}")
        end
        if installed.default_headers.to_h != entry["default_headers"].to_h
          changes << "Default headers become #{header_names(entry['default_headers'])}"
        end
        changes << "Its rate limit changes" if installed.rate_limit.to_h != entry["rate_limit"].to_h
        changes << "Its description changes" if installed.description.to_s != entry["description"].to_s
        secrets = plan_secrets(key, entry, installed, old)
        auth_config = new_auth_config(entry, secrets)
        if reconnect?(installed, entry, auth_config)
          changes << "Must be connected again"
          callout("reconnect", "#{line(installed.name)} must be connected again after the upgrade: its sign-in settings (server, scopes, client or flow) change")
        end
        operations = plan_operations(entry, installed)
        moved = operations.any? { |operation| operation[:action] != "keep" }
        action = changes.any? || moved || auth_config != installed.auth_config.to_h ? "update" : "keep"
        @changed_connector_ids << installed.id if action == "update"
        @plan.connectors << { key: key, name: installed.name, action: action, connector_id: installed.id, host_from: host_from,
                              host_to: host_to, base_url: normalized_url(entry["base_url"]), auth_config: auth_config,
                              changes: changes, operations: operations }
      end

      def create_connector(key, entry)
        name = entry["name"]
        name = copy_name(name) if @taken_names.include?(name)
        @taken_names << name
        host = Permissions.host_of(entry["base_url"])
        if @known_hosts.include?(host)
          changes = [ "Adds #{line(name)}, calling #{host}" ]
        else
          changes = [ "Adds #{line(name)}, calling #{host}, which this project has not called before" ]
          callout("new_host", "#{line(name)} is new and calls #{host}, which this project has not called before")
        end
        secrets = ConnectorRules.secret_names(entry["auth_type"], entry["auth_config"]).map do |secret|
          auth_key = secret_key(entry, secret)
          new_secret(key, entry, secret, name, Permissions.host_of(secret_url(auth_key, entry["auth_config"], entry["base_url"])), auth_key: auth_key)
        end
        @plan.secrets.concat(secrets)
        operations = Array(entry["operations"]).map { |operation| added_operation(name, operation) }
        @plan.connectors << { key: key, name: name, action: "create", host_from: nil, host_to: host,
                              base_url: normalized_url(entry["base_url"]), changes: changes, operations: operations }
      end

      def remove_connector(key, installed)
        operations = @upgrader.installed_operations(installed).map do |operation|
          used = steps_on_operation(operation)
          used.each do |step|
            @blockers << "#{step_label(step)} targets #{line(installed.name)} / #{line(operation.name)}, which version #{@plan.to.version} removes"
          end
          { name: operation.name, action: "remove", operation_id: operation.id, label: operation_label(operation), changes: [] }
        end
        @changed_connector_ids << installed.id
        @plan.connectors << { key: key, name: installed.name, action: "remove", connector_id: installed.id, host_from: installed.host,
                              host_to: nil, changes: [ "#{line(installed.name)} is not in version #{@plan.to.version}; it is turned off" ],
                              operations: operations }
      end

      def copy_name(name)
        candidates = [ "#{name} (#{@package.namespace})" ] + (2..50).map { |n| "#{name} (#{@package.namespace} #{n})" }
        candidates.find { |candidate| @taken_names.exclude?(candidate) } || "#{name} (#{@plan.to.version})"
      end

      # A field that no longer says what the installed version said was edited in the project after the install; the
      # upgrade would replace it, so the person is told which one.
      def local_edits(installed, old)
        return unless old

        edited = []
        edited << "base URL" if installed.base_url != normalized_url(old["base_url"])
        edited << "sign-in" if installed.auth_type != old["auth_type"] || plain_auth(installed.auth_config) != plain_auth(old["auth_config"])
        edited << "default headers" if installed.default_headers.to_h != old["default_headers"].to_h
        edited << "description" if installed.description.to_s != old["description"].to_s
        old_operations = Array(old["operations"]).index_by { |operation| operation["name"] }
        @upgrader.installed_operations(installed).each do |operation|
          shipped = old_operations[operation.name]
          edited << "operation #{line(operation.name)}" if shipped.nil? || operation_fields(operation) != shipped_fields(shipped)
        end
        return if edited.empty?

        callout("local_edit", "#{line(installed.name)} was changed in this project after it was installed (#{edited.join(', ')}); " \
                              "the upgrade replaces those changes with version #{@plan.to.version}")
      end

      # Where a secret ends up: the host, with the port when it is not the https default, since another port is another
      # service.
      def destination(url)
        uri = URI.parse(url.to_s)
        host = uri.host.to_s.downcase
        uri.port && uri.port != 443 ? "#{host}:#{uri.port}" : host
      rescue URI::InvalidURIError
        ""
      end

      def plain_auth(config) = config.to_h.except(*SECRET_KEYS)

      def normalized_url(url) = url.to_s.sub(%r{/+\z}, "")

      def header_names(headers)
        names = headers.to_h.keys.map { |name| line(name) }.sort
        names.empty? ? "none" : names.join(", ")
      end

      # ---- secrets -------------------------------------------------------------

      # The Config Item each package secret name reads today, by the auth_config key that names it.
      def installed_items(installed, old)
        return {} unless old

        SECRET_KEYS.each_with_object({}) do |key, map|
          shipped = old.dig("auth_config", key)
          current = installed.auth_config.to_h[key]
          map[shipped] = current if shipped.is_a?(String) && current.is_a?(String)
        end
      end

      def secret_url(auth_key, config, base_url)
        Rest::SecretBindings::TOKEN_HOST_KEYS.include?(auth_key) ? config.to_h["token_url"] : base_url
      end

      def secret_key(entry, secret) = SECRET_KEYS.find { |candidate| entry.dig("auth_config", candidate) == secret }

      def reconnect?(installed, entry, auth_config)
        from = ConnectorRules.oauth_binding(installed.auth_type, installed.auth_config, installed.base_url)
        to = ConnectorRules.oauth_binding(entry["auth_type"], auth_config, entry["base_url"])
        (from || to) && from != to
      end

      def plan_secrets(key, entry, installed, old)
        current = installed_items(installed, old)
        rows = SECRET_KEYS.filter_map do |auth_key|
          secret = entry.dig("auth_config", auth_key)
          next unless secret.is_a?(String)

          item = current[secret]
          host_from = destination(secret_url(auth_key, installed.auth_config, installed.base_url))
          host_to = destination(secret_url(auth_key, entry["auth_config"], entry["base_url"]))
          base = { id: "#{key}.#{auth_key}", auth_key: auth_key, connector: installed.name, name: secret, host_from: host_from, host_to: host_to }
          if item.nil?
            new_secret(key, entry, secret, installed.name, host_to, auth_key: auth_key)
          elsif host_from == host_to
            base.merge(item: item, status: "kept")
          else
            callout("secret_destination", "#{line(item)} would be sent to #{host_to} instead of #{host_from}")
            base.merge(item: item, fallback: @upgrader.free_item_name(secret), status: "confirm")
          end
        end
        @plan.secrets.concat(rows)
        rows
      end

      def new_secret(key, entry, secret, connector_name, host, auth_key: nil)
        auth_key ||= secret_key(entry, secret)
        @new_items ||= {}
        item = @new_items[secret] ||= @upgrader.free_item_name(secret)
        callout("new_secret", "#{line(connector_name)} will send a new secret, #{line(item)}, to #{host}; add its value from the checklist")
        { id: "#{key}.#{auth_key}", auth_key: auth_key, connector: connector_name, name: secret, host_from: nil, host_to: host,
          item: item, status: "new" }
      end

      # The connector's auth_config once applied, before the person's confirmations: a confirmation can only swap a
      # pending item for the one it reads today.
      def new_auth_config(entry, secrets)
        config = entry["auth_config"].to_h.deep_dup
        secrets.each { |secret| config[secret[:auth_key]] = secret[:status] == "confirm" ? secret[:fallback] : secret[:item] }
        config
      end

      # ---- operations ----------------------------------------------------------

      def operation_fields(operation) = OPERATION_FIELDS.to_h { |field| [ field, operation.public_send(field) ] }

      def shipped_fields(entry)
        OPERATION_FIELDS.to_h do |field|
          value = { "async_config" => entry["async"], "pagination_config" => entry["pagination"] }.fetch(field) { entry[field] }
          [ field, field == "input_schema" ? value || {} : value ]
        end
      end

      # The package says `async`; the row keeps it as `async_config`.
      def fetch_host_changes(label, shipped_async, installed_async, changes)
        (AsyncRules.result_hosts(shipped_async) - AsyncRules.result_hosts(installed_async)).each do |host|
          changes << "Fetches results from #{line(host)}"
          next if @known_hosts.include?(host)

          callout("new_host", "#{label} fetches results from #{line(host)}, which this project has not called before")
        end
      end

      def operation_label(operation) = "#{operation.http_method} #{operation.path}"

      def plan_operations(entry, installed)
        installed_ops = @upgrader.installed_operations(installed).index_by(&:name)
        shipped = Array(entry["operations"]).index_by { |operation| operation["name"] }
        others = installed.api_operations.where.not(id: installed_ops.values.map(&:id)).pluck(:name)
        (shipped.keys & others).each do |name|
          @blockers << "#{line(installed.name)} already has an operation #{line(name)} that the package did not install"
        end
        removed = installed_ops.keys - shipped.keys
        added = shipped.keys - installed_ops.keys
        renames = renames(removed, added, installed_ops, shipped)
        rows = (installed_ops.keys & shipped.keys).map { |name| changed_operation(installed, installed_ops[name], shipped[name]) }
        rows += renames.map { |from, to| changed_operation(installed, installed_ops[from], shipped[to], renamed_from: from) }
        rows += (removed - renames.keys).map { |name| removed_operation(installed, installed_ops[name]) }
        rows + (added - renames.values).map { |name| added_operation(installed.name, shipped[name]) }
      end

      # An operation that disappears and one that appears at the same method and path, each the only such pair, are the
      # same operation under a new name.
      def renames(removed, added, installed_ops, shipped)
        key = ->(method, path) { [ method.to_s.upcase, path.to_s ] }
        removed.each_with_object({}) do |name, pairs|
          operation = installed_ops[name]
          matches = added.select { |candidate| key.(shipped[candidate]["http_method"], shipped[candidate]["path"]) == key.(operation.http_method, operation.path) }
          back = removed.select { |other| key.(installed_ops[other].http_method, installed_ops[other].path) == key.(operation.http_method, operation.path) }
          pairs[name] = matches.first if matches.one? && back.one?
        end
      end

      def changed_operation(installed, operation, shipped, renamed_from: nil)
        target = shipped_fields(shipped)
        changes = []
        changes << "Renamed from #{line(renamed_from)} to #{line(shipped['name'])}; steps keep targeting it" if renamed_from
        if [ operation.http_method, operation.path ] != [ target["http_method"], target["path"] ]
          changes << "Calls #{target['http_method']} #{line(target['path'])} instead of #{operation_label(operation)}"
        end
        effect_change(installed, operation, target["effect"], changes)
        changes << "Its inputs change" if operation.input_schema.to_h != target["input_schema"].to_h
        changes << "Its cost changes" if [ operation.cost_cents, operation.unit_cost_cents, operation.quantity_path ] !=
                                         target.values_at("cost_cents", "unit_cost_cents", "quantity_path")
        if operation.async_config != target["async_config"]
          changes << "Its asynchronous settings change"
          fetch_host_changes("#{line(installed.name)} / #{line(shipped['name'])}", target["async_config"], operation.async_config, changes)
        end
        changes << "Its pagination changes" if operation.pagination_config != target["pagination_config"]
        changes << "Its image output changes" if operation.response_files != target["response_files"]
        changes << "Its summary or description changes" if [ operation.summary.to_s, operation.description.to_s ] != [ target["summary"].to_s, target["description"].to_s ]
        renamed_blocks(installed, renamed_from, shipped["name"]) if renamed_from
        { name: shipped["name"], action: changes.empty? ? "keep" : "change", operation_id: operation.id, renamed_from: renamed_from,
          label: "#{target['http_method']} #{target['path']}", effect_from: operation.effect, effect_to: target["effect"],
          fields: target.merge("name" => shipped["name"]), changes: changes }
      end

      def effect_change(installed, operation, effect, changes)
        return if effect == operation.effect

        unless Actions::Effect.at_least?(operation.effect, effect)
          changes << "Its effect is raised from #{operation.effect} to #{effect}"
          refused = steps_on_operation(operation).reject { |step| Actions::Effect.at_least?(step.kind_config.to_h["effect"], effect) }
          suffix = refused.any? ? "; #{refused.map { |step| step_label(step) }.join(', ')} will refuse to run until the step is updated" : ""
          callout("effect_raised", "#{line(installed.name)} / #{line(operation.name)} is raised from #{operation.effect} to #{effect}#{suffix}")
          return
        end
        changes << "Its effect is lowered from #{operation.effect} to #{effect}"
      end

      def renamed_blocks(installed, from, to)
        blocks_calling(installed, from).each do |ref|
          callout("operation_renamed", "#{ref} calls #{line(from)}, which is renamed to #{line(to)}; the block stops resolving, " \
                                       "and its steps must move to a newer version before they are saved again")
        end
      end

      def blocks_calling(installed, operation_name)
        ModuleDefinition.for_project(@project).where(kind: "block", rejected_at: nil).filter_map do |definition|
          uses = definition.manifest.to_h["uses"].to_h
          next unless uses["transport"] == "rest" && uses["connection"] == installed.name && uses["operation"] == operation_name

          "#{definition.namespace}/#{definition.slug}@#{definition.version}"
        end
      end

      def removed_operation(installed, operation)
        steps_on_operation(operation).each do |step|
          @blockers << "#{step_label(step)} targets #{line(installed.name)} / #{line(operation.name)}, which version #{@plan.to.version} removes"
        end
        blocks_calling(installed, operation.name).each do |ref|
          callout("operation_removed", "#{ref} calls #{line(operation.name)}, which version #{@plan.to.version} removes; the block stops resolving")
        end
        { name: operation.name, action: "remove", operation_id: operation.id, label: operation_label(operation),
          effect_from: operation.effect, changes: [ "Removed; it is turned off" ] }
      end

      def added_operation(connector_name, shipped)
        if Actions::Effect.needs_approval?(shipped["effect"])
          callout("effect_raised", "#{line(connector_name)} gains #{line(shipped['name'])}, which can #{shipped['effect']}")
        end
        changes = [ "Added" ]
        fetch_host_changes("#{line(connector_name)} / #{line(shipped['name'])}", shipped["async"], nil, changes)
        { name: shipped["name"], action: "add", label: "#{shipped['http_method']} #{shipped['path']}", effect_to: shipped["effect"],
          fields: shipped_fields(shipped).merge("name" => shipped["name"]), changes: changes }
      end

      # ---- modules -------------------------------------------------------------

      def plan_modules
        names = @plan.connectors.to_h { |row| [ @new_entries[row[:key]]&.dig("name"), row[:name] ] }.compact
        @package.modules.each do |entry|
          namespace, slug, version = Modules::Manifest.split_ref(entry["ref"])
          manifest = @package.module_manifest(entry)
          existing = ModuleDefinition.for_project(@project).find_by(kind: entry["kind"], namespace: namespace, slug: slug, version: version)
          row = { ref: entry["ref"], kind: entry["kind"], label: line(manifest.label), action: existing ? "carry" : "create",
                  module_id: existing&.id }
          if existing && !(existing.source_digest == entry["sha256"] && existing.template_install&.identifier == @install.identifier &&
                           !existing.rejected? && !existing.package_revoked?)
            @blockers << "#{entry['ref']} is already in this project with other content; a module version can't be replaced"
          end
          composite_keys(entry, manifest) if manifest.executor == "composite"
          diff_previous(row, entry, manifest, names, namespace, slug, version) if entry["kind"] == "block" && !existing
          @plan.modules << row
        rescue Modules::Manifest::Invalid => e
          @blockers << "#{entry['ref']}: #{e.message}"
        end
      end

      def diff_previous(row, entry, manifest, names, namespace, slug, version)
        previous = @upgrader.installed_modules.select { |definition| definition.kind == "block" && definition.namespace == namespace && definition.slug == slug && definition.version < version }
                           .max_by(&:version)
        return unless previous

        data = manifest.data.deep_dup
        data["uses"]["connection"] = names.fetch(data["uses"]["connection"], data["uses"]["connection"]) if data.dig("uses", "connection").is_a?(String)
        diff = Modules::PortDiff.between(Modules::Manifest.new(previous.manifest), Modules::Manifest.new(data))
        previous_ref = "#{previous.namespace}/#{previous.slug}@#{previous.version}"
        row.merge!(previous: previous_ref, diff: diff)
        steps = steps_on_block(previous_ref)
        steps.each do |step|
          @plan.affected_steps << { workflow_id: step.workflow_id, workflow: line(step.workflow.name), step_id: step.id, step: line(step.name),
                                    from: previous_ref, to: entry["ref"], breaking: diff[:breaking] }
        end
        return unless diff[:breaking] && steps.any?

        callout("breaking_block", "#{entry['ref']} changes #{previous_ref} in ways #{steps.map { |step| step_label(step) }.join(', ')} " \
                                  "may not fit (#{diff[:changes].select { |change| change[:breaking] }.map { |change| [ change[:kind].tr('_', ' '), change[:name] ].compact.join(' ') }.join(', ')}); " \
                                  "those steps stay on #{previous_ref} until you move them")
      end

      def steps_on_block(ref)
        (action_steps.select { |step| step.kind_config.to_h["block"] == ref } +
          composite_steps.select { |step| step.composite.to_h["ref"] == ref }).uniq
      end

      # A composite that names agents, tools or other rows needs the install that brings them; an upgrade brings none.
      def composite_keys(entry, manifest)
        Actions::FileLinks.graph_errors(manifest.graph["steps"]).each { |message| @blockers << "#{entry['ref']}: #{message}" }
        Modules::Composite::PackageKeys.to_ids(manifest.graph["steps"], api_operations: operation_addresses)
      rescue Modules::Composite::PackageKeys::Unmapped
        @blockers << "#{entry['ref']} names agents, tools or other project rows, which an upgrade does not install"
      end

      def operation_addresses
        @operation_addresses ||= begin
          addresses = {}
          add = lambda do |package, identifier|
            package.api_connectors.each do |connector|
              Array(connector["operations"]).each { |operation| addresses[[ connector["key"], operation["name"], identifier ]] = 0 }
            end
          end
          add.(@package, nil)
          @plan.reused.each_value { |install| add.(install.package_version.to_package, install.identifier) }
          addresses
        end
      end

      # The install that brought this one as a dependency pinned the version being replaced; its steps keep their rows.
      def dependents
        root = @install.required_by
        return unless root && root.uninstalled_at.nil?

        callout("dependent", "#{root.identifier}@#{root.version} was installed with version #{@install.version} of this package; " \
                             "its steps keep working, and they stay on the blocks of version #{@install.version} until you move them")
      end

      # ---- runs in flight ------------------------------------------------------

      # A run that is under way reads a connector and its operations when each action starts, so changing them in place
      # would change what an already started run sends.
      def in_flight_blockers
        return if @changed_connector_ids.empty?

        operation_ids = ApiOperation.where(api_connector_id: @changed_connector_ids).pluck(:id)
        workflow_ids = action_steps.select { |step| operation_ids.include?(step.kind_config.to_h["api_operation_id"]) }.map(&:workflow_id).uniq
        return if workflow_ids.empty?

        WorkflowRun.active.where(workflow_id: workflow_ids).includes(:workflow).order(:id).limit(5).each do |run|
          @blockers << "a run of #{line(run.workflow.name)} (##{run.id}) is in progress and uses a connector this upgrade changes; wait for it to finish or stop it"
        end
      end
    end
  end
end
