# frozen_string_literal: true

module Packages
  class Upgrader
    # Writes one confirmed plan, inside Upgrader#apply!'s transaction. Changed rows are re-stamped by the reviewer who
    # confirmed it; rows the new version adds are proposed with the new install, for the caller to approve. Steps are
    # never touched.
    class Apply
      def initialize(upgrader, plan, reviewer, confirmed, user)
        @upgrader = upgrader
        @plan = plan
        @project = upgrader.project
        @reviewer = reviewer
        @confirmed = confirmed
        @user = user
        @created = []
        @changed = []
        @dropped = []
        @bindings = []
      end

      def call
        @new_install = create_install
        @plan.connectors.each { |row| apply_connector(row) }
        @created.concat(InstallRecords.new(install: @new_install, package: @plan.package, items: items, secret_names: new_secret_names,
                                           known: known_rows, user: @user).call)
        carry_modules
        create_setup_items
        @plan.to.increment!(:install_count)
        audit!
        Result.new(install: @new_install, previous: @plan.install, dropped_secrets: @dropped, changed_records: @changed,
                   created_records: @created.sort_by.with_index { |record, index| [ RECORD_ORDER.index(record.class.name), index ] })
      rescue InstallRecords::Refused => e
        raise Error, e.message
      end

      private

      def create_install
        from = @plan.install
        @project.template_installs.create!(
          installed_by: @user, namespace: @plan.to.namespace, slug: @plan.to.slug, version: @plan.to.version,
          commit_sha: @plan.to.commit_sha, package_digest: @plan.to.package_digest, package_version: @plan.to,
          required_by: from.required_by, upgraded_from: from, idempotency_key: "upgrade:#{from.id}:#{@plan.to.ref}"
        )
      end

      def entry(key) = @plan.package.api_connectors.find { |connector| connector["key"] == key }

      # ---- connectors ----------------------------------------------------------

      def apply_connector(row)
        case row[:action]
        when "keep" then move_connector(ApiConnector.find(row[:connector_id]))
        when "update" then update_connector(row)
        when "remove" then ApiConnector.find(row[:connector_id]).update!(enabled: false)
        end
      end

      def move_connector(connector)
        connector.update!(template_install: @new_install)
        ApiOperation.where(api_connector_id: connector.id, template_install_id: @plan.install.id).find_each do |operation|
          operation.update!(template_install: @new_install)
        end
      end

      def update_connector(row)
        connector = ApiConnector.find(row[:connector_id])
        shipped = entry(row[:key])
        errors = ConnectorRules.base_url_errors(row[:base_url], dns: true)
        raise Error, "#{Authoring::ToolText.line(connector.name)} base URL #{errors.to_sentence}" if errors.any?

        @reviewer.restamp!(connector) do
          connector.update!(base_url: row[:base_url], auth_type: shipped["auth_type"], auth_config: confirmed_auth_config(row),
                            default_headers: shipped["default_headers"] || {}, description: shipped["description"],
                            rate_limit: shipped["rate_limit"],
                            template_install: @new_install)
          record_bindings(connector)
        end
        @changed << connector
        row[:operations].each { |operation| apply_operation(connector, operation) }
      end

      # A secret pending confirmation reads its new, empty Config Item unless the person agreed to send the current one.
      def confirmed_auth_config(row)
        config = row[:auth_config].deep_dup
        @plan.secrets.select { |secret| secret[:status] == "confirm" && secret[:id].start_with?("#{row[:key]}.") }.each do |secret|
          if @confirmed.include?(secret[:id])
            config[secret[:auth_key]] = secret[:item]
            @bindings << "#{secret[:item]} → #{secret[:host_to]}"
          else
            @dropped << secret[:id]
          end
        end
        config
      end

      def record_bindings(connector)
        return if @bindings.empty?

        Authoring::Review.record_secret_confirmation!(connector, user: @reviewer.user, bindings: @bindings, user_session: @reviewer.user_session)
        @bindings = []
      end

      def apply_operation(connector, row)
        case row[:action]
        when "keep" then ApiOperation.find(row[:operation_id]).update!(template_install: @new_install)
        when "change"
          operation = ApiOperation.find(row[:operation_id])
          @reviewer.restamp!(operation) { operation.update!(**row[:fields].symbolize_keys, template_install: @new_install) }
          @changed << operation
        when "remove" then ApiOperation.find(row[:operation_id]).update!(enabled: false)
        when "add"
          operation = ApiOperation.new(api_connector: connector, **row[:fields].symbolize_keys)
          @created << Authoring::Review.propose_package!(operation, install: @new_install, user: @user)
        end
      end

      # ---- what InstallRecords creates -----------------------------------------

      def items
        connectors = @plan.connectors.reject { |row| row[:action] == "remove" }.to_h do |row|
          item = if row[:action] == "create"
            Templates::Planner::Item.new(section: "api_connectors", key: row[:key], action: "create", install_name: row[:name])
          else
            Templates::Planner::Item.new(section: "api_connectors", key: row[:key], action: "reuse", existing_id: row[:connector_id])
          end
          [ row[:key], item ]
        end
        modules = @plan.modules.to_h do |row|
          [ row[:ref], Templates::Planner::Item.new(section: "modules", key: row[:ref], action: row[:action] == "carry" ? "reuse" : "create",
                                                    existing_id: row[:module_id]) ]
        end
        { connectors: connectors, modules: modules }
      end

      def new_secret_names
        @plan.secrets.select { |secret| secret[:status] == "new" }.to_h { |secret| [ secret[:name], secret[:item] ] }
      end

      def known_rows
        @plan.reused.each_value.to_h do |install|
          connectors = ApiConnector.for_project(@project).where(template_install: install).includes(:api_operations).to_a
          names = install.package_version.to_package.api_connectors.to_h { |connector| [ connector["key"], connector["name"] ] }
          operations = connectors.flat_map { |connector| connector.api_operations.map { |operation| [ [ connector.package_key, operation.name ], operation ] } }.to_h
          modules = ModuleDefinition.for_project(@project).where(template_install: install)
                                    .index_by { |definition| "#{definition.namespace}/#{definition.slug}@#{definition.version}" }
          [ install.identifier, { connectors: connectors.index_by(&:package_key), names: names, operations: operations, modules: modules } ]
        end
      end

      def carry_modules
        ids = @plan.modules.select { |row| row[:action] == "carry" }.map { |row| row[:module_id] }
        ModuleDefinition.where(id: ids).find_each { |definition| definition.update!(template_install: @new_install) }
      end

      # The Config Items a connector now reads that hold no value yet: a new secret, or one the person did not agree to send
      # to a new host.
      def create_setup_items
        names = @plan.secrets.filter_map do |secret|
          next [ secret[:item], secret[:name] ] if secret[:status] == "new"

          [ secret[:fallback], secret[:name] ] if secret[:status] == "confirm" && @dropped.include?(secret[:id])
        end.uniq
        names.each_with_index do |(item, name), position|
          description = @plan.package.secrets.find { |secret| secret["name"] == name }&.dig("description")
          @new_install.setup_items.create!(kind: "secret", ref: "secret:#{item}", position: position,
                                           detail: { "name" => item, "description" => description, "connector" => true,
                                                     "attach_to" => { "workflow_ids" => [], "step_ids" => [] } })
        end
      end

      def audit!
        counts = ->(records) { records.group_by { |record| record.class.name }.transform_values(&:size) }
        Audit.create!(
          auditable: @new_install, associated: @project, user: @user, username: @user.email, action: "package.upgraded",
          remote_address: @reviewer.user_session&.ip_address,
          audited_changes: { "from" => @plan.from.ref, "to" => @plan.to.ref, "digest" => @plan.to.package_digest,
                             "trust" => Permissions.trust(@plan.to), "plan_digest" => @plan.digest,
                             "previous_install_id" => @plan.install.id, "created" => counts.(@created), "changed" => counts.(@changed),
                             "callouts" => @plan.callouts.map { |callout| callout[:kind] }.uniq,
                             "confirmed_secrets" => @plan.confirmations.map { |secret| secret[:id] } - @dropped, "dropped_secrets" => @dropped },
          comment: "#{@user.email}: upgraded #{@plan.from.ref} to #{@plan.to.ref}"
        )
      end
    end
  end
end
