# frozen_string_literal: true

module Egress
  # One GET to a public https host, with nothing followed and nothing buffered past its limits. Every refusal is a
  # Reply with a redacted message; nothing here raises to the caller.
  class UrlReader
    Reply = Data.define(:ok, :status, :content_type, :body, :error)

    class TooLarge < StandardError; end
    # Not a StandardError on purpose: the resolvers rescue StandardError and would swallow the deadline, then run again
    # with none left (as Actions::Pipeline::SubmitDeadline does).
    class DeadlineExceeded < Exception; end # rubocop:disable Lint/InheritException
    class StopReading < StandardError; end
    class BadRequest < StandardError; end

    OPEN_TIMEOUT_CAP = 10
    ERROR_BODY_BYTES = 16 * 1024
    ERROR_BODY_CHARS = 500

    def self.call(url:, headers:, timeout_seconds:, max_bytes:, redactor:)
      new(url, headers, timeout_seconds, max_bytes, redactor).call
    end

    def initialize(url, headers, timeout, max_bytes, redactor)
      @url = url.to_s
      @headers = headers.to_h
      @timeout = timeout
      @max_bytes = max_bytes
      @redactor = redactor
    end

    def call
      @host = UrlSafetyValidator.safe_parse(@url)&.host.to_s.downcase
      Timeout.timeout(@timeout, DeadlineExceeded) do
        vet
        fetch
      end
      answer
    rescue SafeHttp::UnsafeUrl => e
      refuse("The URL #{e.message}.")
    rescue TooLarge
      refuse("The answer from #{@host} is over #{size_limit}.")
    rescue DeadlineExceeded, Net::OpenTimeout, Net::ReadTimeout, Timeout::Error
      refuse("#{@host} took longer than #{@timeout} seconds to answer.")
    rescue BadRequest
      refuse("Could not build the request to #{@host}: a header is not valid.")
    rescue StandardError => e
      refuse("#{@host} could not be reached (#{e.class.name}).")
    end

    private

    # The name lookups in here can stall as long as any other step of the exchange, so they run inside the deadline.
    def vet
      errors = UrlSafetyValidator.errors_for(@url, require_https: true)
      raise SafeHttp::UnsafeUrl, errors.first if errors.any?

      @uri = URI.parse(@url)
    end

    def size_limit = @max_bytes >= 1024 ? "#{@max_bytes / 1024} KB" : "#{@max_bytes} bytes"

    # The connection dials the address SafeHttp vetted, and the request goes out only after the TLS peer is verified.
    def fetch
      request = build_request
      http = SafeHttp.http_for(@uri, open_timeout: [ @timeout, OPEN_TIMEOUT_CAP ].min, read_timeout: @timeout)
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.max_retries = 0
      @body = String.new(encoding: Encoding::BINARY)
      @started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      http.start { |connection| connection.request(request) { |response| read(response) } }
    rescue StopReading
      nil
    end

    # net-http writes a header name to the socket as it is, so a name that is not a token is refused here whoever sent it.
    def build_request
      raise BadRequest unless @headers.all? { |name, value| RequestCheck.valid_header_name?(name) && RequestCheck.valid_header_value?(value) }

      Net::HTTP::Get.new(@uri, { "Accept-Encoding" => "identity" }.merge(@headers))
    rescue ArgumentError
      raise BadRequest
    end

    def read(response)
      @status = response.code.to_i
      @content_type = response["Content-Type"]
      raise StopReading if (300..399).cover?(@status)

      success = (200..299).cover?(@status)
      raise TooLarge if success && response["Content-Length"].to_i > @max_bytes

      response.read_body do |chunk|
        @body << chunk
        check_deadline!
        next if @body.bytesize <= (success ? @max_bytes : ERROR_BODY_BYTES)
        raise TooLarge if success

        @body = @body.byteslice(0, ERROR_BODY_BYTES)
        raise StopReading
      end
    end

    def check_deadline!
      raise DeadlineExceeded if Process.clock_gettime(Process::CLOCK_MONOTONIC) - @started > @timeout
    end

    def answer
      return refuse("#{@host} redirected the request (#{@status}); redirects are not followed.") if (300..399).cover?(@status)
      return refuse("#{@host} answered #{@status}: #{error_body}") unless (200..299).cover?(@status)

      Reply.new(ok: true, status: @status, content_type: @content_type, body: @body.force_encoding(Encoding::UTF_8), error: nil)
    end

    def error_body
      redact(@body.dup.force_encoding(Encoding::UTF_8).scrub)[0, ERROR_BODY_CHARS]
    end

    def refuse(message) = Reply.new(ok: false, status: @status, content_type: nil, body: nil, error: redact(message))

    def redact(text) = @redactor.respond_to?(:redact_text) ? @redactor.redact_text(text) : @redactor.call(text)
  end
end
