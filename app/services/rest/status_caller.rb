# frozen_string_literal: true

module Rest
  # One read of an asynchronous operation's status. It is an OperationCaller on an unsaved GET, so the connector's own
  # auth, redaction, URL and host checks, SafeHttp, the no-redirect rule and the size cap all apply unchanged.
  class StatusCaller
    DEADLINE_SECONDS = 20

    def self.call(...) = new(...).call

    def initialize(api_operation:, handle:, project:, deadline: DEADLINE_SECONDS)
      @api_operation = api_operation
      @handle = handle
      @project = project
      @deadline = deadline
    end

    def call
      path = Packages::AsyncRules.section(@api_operation.async_config, "status")["path"]
      raise ArgumentError, "the operation declares no status path" if path.blank?
      raise ArgumentError, "the job handle is not usable" unless AsyncResponse.handle_format?(@handle)

      status = ApiOperation.new(api_connector: @api_operation.api_connector, name: @api_operation.name, http_method: "GET",
                                path: path, effect: "read")
      OperationCaller.call(operation: status, arguments: { "path" => { "handle" => @handle } }, project: @project,
                           deadline: @deadline).tap { |result| result.file&.io&.close! }
    end
  end
end
