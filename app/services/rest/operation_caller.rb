# frozen_string_literal: true

module Rest
  class OperationCaller
    OPEN_TIMEOUT = 10
    READ_TIMEOUT = 120
    PAGINATION_BUDGET = 120
    MAX_BYTES = Step::ACTION_OUTPUT_MAX_BYTES
    ERROR_EXCERPT = 500
    FILE_MAX_NESTING = 20
    NOT_SENT = [ Net::OpenTimeout, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH,
                 Errno::EADDRNOTAVAIL, SocketError ].freeze
    NOT_CONNECTED = [ OauthTokens::NotConnected, OauthTokens::TokenUnavailable, OauthSettings::MissingClient ].freeze
    VERBS = { "GET" => Net::HTTP::Get, "POST" => Net::HTTP::Post, "PUT" => Net::HTTP::Put,
              "PATCH" => Net::HTTP::Patch, "DELETE" => Net::HTTP::Delete }.freeze

    class TooLarge < StandardError; end
    # Not a StandardError: the resolver and Net::HTTP rescue StandardError around the very calls this interrupts, and
    # would swallow the deadline.
    class DeadlineExceeded < Exception; end # rubocop:disable Lint/InheritException

    Result = Struct.new(:ok, :structured, :text, :error, :unknown, :status, :config_item_names, :redactor,
                        :headers, :notes, :file, :charged, keyword_init: true) do
      def initialize(notes: [], charged: false, **rest)
        super
      end

      def ok? = ok == true
      def unknown? = unknown == true
    end

    def self.call(...) = new(...).call

    # deadline: total seconds for the whole exchange. Net::HTTP's read_timeout bounds each socket read only, so a
    # server that drips a byte at a time would otherwise hold the caller until MAX_BYTES; runs keep no deadline.
    # extra_headers: sent after the connector's default headers (never a credential or transport header).
    # capture_headers: response header names kept, downcased, in Result#headers.
    def initialize(operation:, arguments:, project:, read_timeout: READ_TIMEOUT, deadline: nil, extra_headers: {},
                   capture_headers: [])
      @extra_headers = extra_headers
      @capture_headers = Array(capture_headers).map { |name| name.to_s.downcase }
      @captured = {}
      @read_timeout = read_timeout
      @deadline = @total = deadline
      @operation = operation
      @connector = operation.api_connector
      @arguments = arguments
      @project = project
      @verb = operation.http_method
      @redactor = Actions::SecretRedactor.new
      @config_item_names = []
      @file_field = operation.response_file
      @declaration_errors = declaration_errors(operation)
      @max_bytes = @file_field ? Packages::ResponseFileRules.max_bytes(operation.response_files) : MAX_BYTES
      @pagination = Pagination.new(operation.pagination_config) if paginating?
      prepare_pagination if @pagination
    end

    attr_reader :max_bytes

    def call = run

    # A read rejected with 401 gets exactly one refreshed token and one more request, built by the block from that
    # token (a paginated caller rebuilds its current page). Any other effect is never re-sent: the first request may
    # have been applied before the provider rejected the token. The deadline wraps each HTTP attempt, never a token
    # call: a Timeout interrupt can't be shielded inside an ActiveRecord transaction, and cutting a refresh between
    # the provider rotating a refresh token and the row saving it would break the connection.
    def perform_with_token_retry(request)
      result = within_deadline { attempt(request) }
      return result unless result.first == 401 && retry_after_rejection?(request)

      token = refresh_token_after(request)
      fresh = yield(token)
      fresh.secrets.each { |secret| @redactor.add(secret) }
      @connected = false
      @status = nil
      within_deadline { attempt(fresh) }
    end

    private

    def run
      return failure("#{@operation.name} belongs to another project") unless own_connector?
      return failure("#{@connector.name} #{@operation.name} has an invalid image declaration (#{@declaration_errors.first}); nothing was sent") if @declaration_errors.any?

      url_errors = within_deadline { UrlSafetyValidator.errors_for(@connector.base_url, require_https: true) }
      return failure("#{@connector.name} base URL #{url_errors.join(', ')}") if url_errors.any?

      request = build_request(page: @pagination ? { query_overrides: @pagination.first_params } : {})
      @config_item_names = request.config_item_names
      register_secrets(request)
      send_request(request)
    rescue RequestBuilder::Invalid, *NOT_CONNECTED => e
      failure(e.message)
    rescue DeadlineExceeded
      timed_out
    end

    def declaration_errors(operation)
      return [] if operation.response_files.nil?

      Packages::ResponseFileRules.errors(operation.response_files, async: operation.async?, pagination: operation.paginated?,
                                                                   http_method: operation.http_method)
    end

    def own_connector?
      @connector.present? && @connector.scope_type == "Project" && @connector.scope_id == @project.id
    end

    def paginating? = @operation.paginated? && @operation.effect == "read"

    def prepare_pagination
      @deadline = @total = [ @deadline, PAGINATION_BUDGET ].compact.min
      @capture_headers |= [ "link" ] if @pagination.link_header?
    end

    def register_secrets(request)
      request.secrets.each { |secret| @redactor.add(secret) }
      @redactor.add(request.uri.to_s) if @connector.auth_type == "api_key_query"
    end

    def send_request(request)
      return follow_pages(request) if @pagination

      status, content_type, body = perform_with_token_retry(request) { |token| build_request(access_token: token) }
      log("status=#{status}")
      classify(status, content_type, body)
    rescue SafeHttp::UnsafeUrl => e
      failure("#{@connector.name} URL #{e.message}")
    rescue Pagination::Invalid => e
      failure(e.message.delete_prefix("page #{@page}: "))
    rescue RequestBuilder::Invalid, *NOT_CONNECTED => e
      failure(e.message)
    rescue DeadlineExceeded
      timed_out
    rescue TooLarge
      too_large
    rescue StandardError => e
      unexpected(e)
    end

    def too_large
      return failure("#{@connector.name} answered with more than #{MAX_BYTES / 1.megabyte} MB", unknown: @verb != "GET", status: @status) unless @file_field

      message = "#{@connector.name} answered with more than #{ActiveSupport::NumberHelper.number_to_human_size(@max_bytes)}"
      return charged_failure(message, status: @status) if @status&.between?(200, 299)

      failure(message, unknown: @verb != "GET", status: @status)
    end

    def build_request(access_token: nil, page: {})
      RequestBuilder.build(operation: @operation, arguments: @arguments, connector: @connector, project: @project,
                           extra_headers: @extra_headers, access_token: access_token, **page)
    end

    def follow_pages(request)
      @started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      max = Packages::PaginationRules.max_pages(@operation.pagination_config)
      @page_args = { query_overrides: @pagination.first_params }
      first_body = nil
      items = []
      bytes = 0
      1.step do |page|
        @page = page
        @deadline = remaining
        @captured.clear
        begin
          status, content_type, body = perform_with_token_retry(request) { |token| build_request(access_token: token, page: @page_args).tap { retry_budget } }
        rescue TooLarge
          raise if page == 1

          return paged(first_body, items, @status, stopped_note(page - 1, "the size limit"))
        end
        @pagination.seen!(request.uri) if page == 1 && @pagination.link_header?
        log("page=#{page} status=#{status}")
        reply = classify(status, content_type, body)
        return reply unless reply.ok?
        return failure("#{@connector.name} did not answer #{described} with JSON") if reply.structured.nil?

        page_items = @pagination.items(reply.structured, page: page)
        bytes += page == 1 ? @pagination.encoded_size(reply.structured, nested: false) : @pagination.encoded_size(page_items)
        return paged(first_body, items, status, stopped_note(page - 1, "the size limit")) if page > 1 && bytes > MAX_BYTES

        first_body ||= reply.structured
        items.concat(page_items)
        upcoming = following_page(reply.structured, page, page_items)
        return paged(first_body, items, status) unless upcoming
        return paged(first_body, items, status, stopped_note(page, "the page limit")) if page >= max

        unless page_slot?
          @page = nil
          return failure("#{@connector.name} reached its rate limit at page #{page + 1}")
        end

        @page = page + 1
        @page_args = upcoming
        request = build_request(page: upcoming)
        register_secrets(request)
      end
    end

    def retry_budget
      @deadline = remaining
      @captured.clear
    end

    def following_page(body, page, page_items)
      if @pagination.link_header?
        uri = @pagination.next_uri(@captured["link"], connector: @connector)
        { page_uri: uri } if uri
      else
        params = @pagination.next_params(body, page: page, items: page_items)
        { query_overrides: params } if params
      end
    end

    def page_slot?
      budget = @connector.rate_limit_budget
      budget.nil? || Actions::RateLimiter.acquire_request(budget)
    end

    def remaining
      left = @total - (Process.clock_gettime(Process::CLOCK_MONOTONIC) - @started)
      raise DeadlineExceeded unless left.positive?

      left
    end

    def stopped_note(pages, reason) = "Read #{pages} #{'page'.pluralize(pages)} and stopped at #{reason}; more pages exist."

    def paged(first_body, items, status, note = nil)
      Result.new(ok: true, structured: @pagination.combine(first_body, items), text: nil, error: nil, unknown: false, status: status,
                 config_item_names: @config_item_names, redactor: @redactor.method(:redact_text), headers: {},
                 notes: [ note ].compact)
    end

    def refresh_token_after(request)
      OauthTokens.refresh_after_rejection!(@connector, request.access_token)
    rescue *NOT_CONNECTED
      raise
    rescue StandardError => e
      log("token refresh failed: #{e.class}")
      raise OauthTokens::TokenUnavailable, "#{@connector.name} could not refresh its token. Check its client ID and secret."
    end

    def retry_after_rejection?(request)
      @connector.auth_type == "oauth2" && @operation.effect == "read" && request.access_token.present?
    end

    def attempt(request)
      url_errors = UrlSafetyValidator.errors_for(request.uri.to_s, require_https: true)
      raise SafeHttp::UnsafeUrl, url_errors.join(", ") if url_errors.any?

      perform(request)
    end

    def perform(request)
      net = net_request(request)
      http = SafeHttp.http_for(request.uri, open_timeout: OPEN_TIMEOUT, read_timeout: @read_timeout)
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.max_retries = 0
      body = +""
      content_type = nil
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      http.start do |connection|
        @connected = true
        connection.request(net) do |response|
          @status = response.code.to_i
          content_type = response["Content-Type"]
          @capture_headers.each { |name| @captured[name] = response[name] if response[name] }
          response.read_body do |chunk|
            body << chunk
            raise TooLarge if body.bytesize > @max_bytes

            check_deadline!(started)
          end
        end
      end
      check_deadline!(started)
      [ @status, content_type, body.force_encoding(Encoding::UTF_8).scrub! ]
    end

    # Net::HTTP's timeouts bound each connect and each read, so a server dripping header or body bytes never trips
    # them. Timeout interrupts the exchange wherever it is (http.start's ensure closes the socket); the chunk check
    # below it covers a deadline of 0.
    def within_deadline(&)
      return yield unless @deadline&.positive?

      Timeout.timeout(@deadline, DeadlineExceeded, &)
    end

    def timed_out
      failure("#{@connector.name} took longer than #{@total.to_i} seconds to answer #{described}", unknown: @verb != "GET", status: @status)
    end

    def check_deadline!(started)
      raise DeadlineExceeded if @deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) - started > @deadline
    end

    def net_request(request)
      net = VERBS.fetch(request.http_method).new(request.uri, request.headers)
      net.body = request.body if request.body
      net
    rescue ArgumentError
      raise RequestBuilder::Invalid, "Could not build #{described}: a header value contains a line break."
    end

    def classify(status, content_type, body)
      case status
      when 200..299 then success(status, content_type, body)
      when 300..399
        failure("#{@connector.name} redirected #{described} (#{status}); redirects are not followed",
                unknown: @verb != "GET", status: status)
      when 400..499 then failure(answered(status, body), status: status)
      else failure(answered(status, body), unknown: true, status: status)
      end
    end

    def success(status, content_type, body)
      return file_success(status, content_type, body) if @file_field

      structured = json?(content_type) ? parse(body) : nil
      text = structured.nil? ? @redactor.redact_text(body) : nil
      Result.new(ok: true, structured: @redactor.redact(structured), text: text, error: nil, unknown: false, status: status,
                 config_item_names: @config_item_names, redactor: @redactor.method(:redact_text),
                 headers: captured_headers)
    end

    def file_success(status, content_type, body)
      structured = json?(content_type) ? parse(body, max_nesting: FILE_MAX_NESTING, allow_duplicate_key: false) : nil
      return charged_failure("#{@connector.name} did not answer #{described} with JSON", status: status) if structured.nil?

      extracted = ResponseFiles.extract(structured, field: @file_field, label: @connector.name,
                                                    provenance: ResponseFiles.provenance(@operation, @arguments))
      return charged_failure(extracted.error, status: status) if extracted.error

      begin
        Result.new(ok: true, structured: @redactor.redact(extracted.structured), file: extracted.file, error: nil, unknown: false,
                   status: status, config_item_names: @config_item_names, redactor: @redactor.method(:redact_text),
                   headers: captured_headers)
      rescue Exception # rubocop:disable Lint/RescueException
        extracted.file.io.close!
        raise
      end
    rescue StandardError => e
      log("#{e.class} while reading the answer")
      charged_failure("#{@connector.name} sent an answer Aixle Flow could not read", status: status)
    end

    def captured_headers = @captured.transform_values { |value| @redactor.redact_text(value.to_s) }

    def json?(content_type)
      content_type.to_s.split(";").first.to_s.strip.match?(%r{\Aapplication/(?:[\w.-]+\+)?json\z}i)
    end

    def parse(body, max_nesting: nil, **options)
      body.blank? ? nil : JSON.parse(body, max_nesting: max_nesting || 100, **options)
    rescue JSON::ParserError
      nil
    end

    def answered(status, body)
      excerpt = AssetLink.redact(@redactor.redact_text(body.to_s)).strip[0, ERROR_EXCERPT]
      excerpt = ResponseFiles.without_data(excerpt) if @file_field
      [ "#{@connector.name} answered #{status} to #{described}", excerpt.presence ].compact.join(": ")
    end

    def described = "#{@verb} #{@operation.path}"

    def unexpected(error)
      log("#{error.class}: #{@redactor.redact_text(error.message)}")
      failure("#{@connector.name} could not complete #{described} (#{error.class.name})", unknown: sent?(error))
    end

    def sent?(error)
      return false if NOT_SENT.any? { |klass| error.is_a?(klass) }
      return false if error.is_a?(OpenSSL::SSL::SSLError) && error.message.start_with?("SSL_connect")

      @connected == true
    end

    def log(message)
      Rails.logger.info("[Rest::OperationCaller] operation=#{@operation.id} #{described} #{AssetLink.redact(message)}")
    end

    def charged_failure(message, status:) = failure(message, status: status).tap { |result| result.charged = true }

    def failure(message, unknown: false, status: nil)
      message = "page #{@page}: #{message}" if @page
      Result.new(ok: false, structured: nil, text: nil, error: @redactor.redact_text(message.to_s), unknown: unknown,
                 status: status, config_item_names: @config_item_names, redactor: @redactor.method(:redact_text),
                 headers: {})
    end
  end
end
