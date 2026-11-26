# frozen_string_literal: true

module Connectors
  module Transports
    class Rest < Transport
      transport :rest, target: "rest_operation", position: 3

      def connections(project)
        scoped(project).order("api_connectors.name", :name)
      end

      def connection_for(kind_config, project) = scoped(project).find_by(id: kind_config["api_operation_id"])

      def awaiting_connections(project) = awaiting_scoped(project).order("api_connectors.name", :name)

      def awaiting_connection_for(kind_config, project) = awaiting_scoped(project).find_by(id: kind_config["api_operation_id"])

      def connection_of(action_call) = action_call.api_operation

      def unavailable_reason(kind_config, project) = Packages::RevocationCheck.new(project).refusal(kind_config)

      def connection_associations = [ { api_operation: :api_connector } ]

      def operations(api_operation)
        [ Operation.new(key: api_operation.id.to_s, name: api_operation.name, description: api_operation.description,
                        input_schema: api_operation.input_schema || {}, output_schema: nil,
                        base_effect: Actions::Effect.base_for_operation(api_operation), drifted: false,
                        cost_cents: api_operation.cost_cents, unit_cost_cents: api_operation.unit_cost_cents,
                        quantity_path: api_operation.quantity_path) ]
      end

      def target_attributes(api_operation, _operation)
        { api_operation_id: api_operation.id, http_method: api_operation.http_method, path: api_operation.path,
          async: api_operation.async_summary }
      end

      def needs_connection?(api_operation) = ::Rest::OauthTokens.needs_connection?(api_operation.api_connector)

      def owner(api_operation) = api_operation&.api_connector&.name

      def target_name(api_operation, operation)
        api_operation ? "#{api_operation.http_method} #{api_operation.path}" : operation.name
      end

      def label(api_operation, operation)
        "#{owner(api_operation) || 'the REST connector'} · #{target_name(api_operation, operation)}"
      end

      def scope_of(api_operation) = api_operation.api_connector.scope

      def operation_noun = "operation"

      def config_label(kind_config, project)
        api_operation = project && project_operations(project).find_by(id: kind_config["api_operation_id"])
        api_operation ? label(api_operation, nil) : "the REST operation"
      end

      def async_for?(api_operation) = api_operation.async?

      def uses_action_jobs? = true

      def job_deadline_seconds(api_operation)
        api_operation.async? ? ::Packages::AsyncRules.deadline_seconds(api_operation.async_config) : nil
      end

      def rate_limit(api_operation)
        connector = api_operation.api_connector
        config = connector.rate_limit.to_h.stringify_keys
        return if config.empty?

        Connectors::RateLimit.new(key: "api_connector:#{connector.id}", requests: config["requests"],
                                  per_seconds: config["per_seconds"], concurrency: config["concurrency"])
      end

      def poll_hint_seconds(api_operation)
        hint = Integer(api_operation.async_config.to_h.stringify_keys["poll_hint_seconds"], exception: false) if api_operation.async?
        hint if hint&.positive?
      end

      def call(connection:, operation:, arguments:, context:)
        return submit(connection, arguments, context) if connection.async?

        result = ::Rest::OperationCaller.call(operation: connection, arguments: arguments, project: context.project)
        port_result(result)
      end

      # Enabled is not required: a call already sent completes, whatever happened to the row since.
      def status(port_handle)
        project = Project.find_by(id: port_handle["project_id"])
        operation = project && status_operation(project, port_handle)
        return Connectors::JobStatus.new(state: "failed", error: "The REST operation was removed") unless operation
        return Connectors::JobStatus.new(state: "failed", error: "#{operation.api_connector.name} is no longer asynchronous") unless usable_status?(operation, port_handle["handle"])

        result = ::Rest::StatusCaller.call(api_operation: operation, handle: port_handle["handle"], project: project)
        ::Rest::AsyncResponse.job_status(result, operation.async_config)
      end

      # One status read, then the inline result or the file. A download that fails is a known failure: the provider did
      # its work, so the call is not unknown.
      def finish(port_handle)
        project = Project.find_by(id: port_handle["project_id"])
        operation = project && status_operation(project, port_handle)
        return Result.new(error: "The REST operation was removed") unless operation
        return Result.new(error: "#{operation.api_connector.name} is no longer asynchronous") unless usable_status?(operation, port_handle["handle"])

        reply = ::Rest::StatusCaller.call(api_operation: operation, handle: port_handle["handle"], project: project)
        job = ::Rest::AsyncResponse.job_status(reply, operation.async_config)
        label = operation.api_connector.name
        return Result.new(error: not_finished_message(label, job)) unless job.state == "done"

        result_section = ::Packages::AsyncRules.section(operation.async_config, "result")
        return Result.new(ok: true, structured: json_value(job.result), status: reply.status) if result_section["result_path"]

        fetch_file(operation, reply, result_section, label)
      end

      private

      def not_finished_message(label, job)
        return "#{label} could not be asked for its result: #{job.error}" if job.transient

        "#{label} is no longer finished"
      end

      def fetch_file(operation, reply, result_section, label)
        url = ::Rest::AsyncResponse.dig(reply.structured, result_section["result_url_path"].to_s)
        download = ::Rest::MediaDownloader.call(url: url.is_a?(String) ? url : nil, connector: operation.api_connector,
                                                async_config: operation.async_config)
        unless download.ok
          return Result.new(error: "#{label} finished, but its file could not be fetched: #{download.error}", status: reply.status)
        end

        file = Connectors::FileResult.new(io: download.file, content_type: download.content_type, bytes: download.bytes)
        Result.new(ok: true, file: file, status: reply.status)
      end

      def port_result(result)
        Result.new(**result.to_h.except(:headers).merge(structured: json_value(result.structured)))
      end

      def submit(api_operation, arguments, context)
        config = api_operation.async_config.to_h.stringify_keys
        name = config["idempotency_header"]
        extra = name && context.idempotency_key ? { name => context.idempotency_key } : {}
        capture = config.dig("handle", "header")
        return incomplete(api_operation) unless job_deadline_seconds(api_operation)

        result = ::Rest::OperationCaller.call(operation: api_operation, arguments: arguments, project: context.project,
                                              extra_headers: extra, capture_headers: Array(capture))
        return port_result(result) unless result.ok?

        handle = ::Rest::AsyncResponse.handle(result, config, api_operation.api_connector)
        return Result.new(ok: true, structured: { "handle" => handle }, status: result.status,
                          config_item_names: result.config_item_names) if handle

        Result.new(unknown: true, status: result.status, config_item_names: result.config_item_names,
                   error: "#{api_operation.api_connector.name} accepted the request but returned no job handle Aixle Flow can use")
      end

      def incomplete(api_operation)
        Result.new(error: "#{api_operation.api_connector.name} has incomplete asynchronous settings: no deadline")
      end

      def usable_status?(operation, handle)
        operation.async? && ::Rest::AsyncResponse.handle_format?(handle) &&
          ::Packages::AsyncRules.section(operation.async_config, "status")["path"].present?
      end

      def status_operation(project, port_handle)
        project_operations(project).where(api_connectors: { archived_at: nil })
                                                                    .includes(:api_connector)
                                                                    .find_by(id: port_handle.dig("kind_config", "api_operation_id"))
      end

      def json_value(structured)
        case structured
        when nil, Hash, Array then structured
        else JSON.generate(structured)
        end
      end

      def project_operations(project)
        ApiOperation.joins(:api_connector).where(api_connectors: { scope_type: "Project", scope_id: project.id })
      end

      def scoped(project)
        ApiOperation.enabled.joins(:api_connector).merge(ApiConnector.for_project(project).enabled).includes(:api_connector)
      end

      # The operation and its connector are each enabled or waiting for their first review, and at least one waits. A row a
      # person reviewed and then switched off, rejected or that its publisher revoked is never usable.
      def awaiting_scoped(project)
        usable = lambda do |table|
          "(#{table}.enabled OR (#{table}.reviewed_at IS NULL AND #{table}.rejected_at IS NULL AND #{table}.package_revoked_at IS NULL))"
        end
        ApiOperation.joins(:api_connector).merge(ApiConnector.for_project(project))
                    .where(usable.call("api_operations")).where(usable.call("api_connectors"))
                    .where.not("api_operations.enabled AND api_connectors.enabled").includes(:api_connector)
      end
    end
  end
end
