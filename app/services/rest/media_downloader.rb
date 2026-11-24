# frozen_string_literal: true

module Rest
  # Fetches the file an asynchronous operation produced. The URL comes out of a provider's answer, so it is untrusted:
  # it may only name the connector's own host or a declared result host (exact match), over https on the default port,
  # and the file is read without the connector's credentials, without following a redirect, and into a Tempfile with
  # the byte cap enforced while streaming. Every error names the host and path, never the query (it may sign the URL).
  class MediaDownloader
    DEADLINE_SECONDS = 600
    OPEN_TIMEOUT = 10
    READ_TIMEOUT = 60
    OCTET_STREAM = "application/octet-stream"

    Download = Data.define(:ok, :file, :content_type, :bytes, :error)

    class Refused < StandardError; end
    # Not a StandardError: Net::HTTP rescues StandardError around the very reads this interrupts.
    class DeadlineExceeded < Exception; end # rubocop:disable Lint/InheritException

    def self.call(...) = new(...).call

    def initialize(url:, connector:, async_config:)
      @url = url.to_s
      @connector = connector
      @config = async_config
    end

    def call
      uri = checked_uri
      file = Tempfile.new("media_download_", binmode: true)
      begin
        content_type = Timeout.timeout(DEADLINE_SECONDS, DeadlineExceeded) { fetch(uri, file) }
        file.flush
        verify_sniffed_type!(file)
        file.rewind
        Download.new(ok: true, file: file, content_type: content_type, bytes: file.size, error: nil)
      rescue StandardError, DeadlineExceeded => e
        file.close!
        raise unless e.is_a?(Refused) || e.is_a?(SafeHttp::UnsafeUrl) || e.is_a?(DeadlineExceeded) || network_error?(e)

        failure(describe(e, uri))
      end
    rescue Refused => e
      failure(e.message)
    end

    private

    def network_error?(error)
      error.is_a?(SystemCallError) || error.is_a?(SocketError) || error.is_a?(IOError) ||
        error.is_a?(Net::OpenTimeout) || error.is_a?(Net::ReadTimeout) || error.is_a?(OpenSSL::SSL::SSLError)
    end

    def describe(error, uri)
      case error
      when Refused then error.message
      when SafeHttp::UnsafeUrl then "#{shown(uri)} #{error.message}"
      when DeadlineExceeded then "#{shown(uri)} took longer than #{DEADLINE_SECONDS} seconds to send the file"
      else "#{shown(uri)} could not be read (#{error.class.name})"
      end
    end

    def failure(message) = Download.new(ok: false, file: nil, content_type: nil, bytes: 0, error: message)

    def shown(uri) = "#{uri.host}#{uri.path}"

    def checked_uri
      uri = URI.parse(@url)
      raise Refused, "the result URL is not an https URL" unless uri.is_a?(URI::HTTPS) && uri.host.present?
      raise Refused, "#{shown(uri)} carries credentials" if uri.userinfo
      raise Refused, "#{shown(uri)} is not on the default https port" unless uri.port == 443
      raise Refused, "#{uri.host} is not the connector's host or a declared result host" unless allowed_hosts.include?(uri.host.downcase)

      errors = UrlSafetyValidator.errors_for(@url, require_https: true)
      raise Refused, "#{shown(uri)} #{errors.to_sentence}" if errors.any?

      uri
    rescue URI::InvalidURIError
      raise Refused, "the result URL is not a valid URL"
    end

    def allowed_hosts
      [ @connector.host.to_s.downcase.presence, *Packages::AsyncRules.result_hosts(@config) ].compact
    end

    def declared_types
      Array(Packages::AsyncRules.section(@config, "result")["content_types"]).map { |type| type.to_s.downcase }
    end

    # A row that bypassed validation can hold anything here; the platform default and ceiling apply, and nothing raises.
    def max_bytes
      declared = Integer(Packages::AsyncRules.section(@config, "result")["max_bytes"], exception: false)
      declared = Packages::AsyncRules::DEFAULT_MEDIA_BYTES unless declared&.positive?
      [ declared, Packages::AsyncRules::MAX_MEDIA_BYTES ].min
    end

    def fetch(uri, file)
      http = SafeHttp.http_for(uri, open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT)
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.max_retries = 0
      content_type = nil
      http.start do |connection|
        connection.request(Net::HTTP::Get.new(uri.request_uri, { "Accept" => declared_types.join(", ") })) do |response|
          code = response.code.to_i
          raise Refused, "#{shown(uri)} redirected (#{code}); redirects are not followed" if (300..399).cover?(code)
          raise Refused, "#{shown(uri)} answered #{code}" unless (200..299).cover?(code)

          content_type = accepted_type(response["Content-Type"], uri)
          stream(response, file, uri)
        end
      end
      content_type
    end

    def accepted_type(header, uri)
      type = header.to_s.split(";").first.to_s.strip.downcase
      return type if declared_types.include?(type)

      raise Refused, "#{shown(uri)} sent #{type.presence || 'no content type'}, not #{declared_types.to_sentence(two_words_connector: ' or ', last_word_connector: ' or ')}"
    end

    def stream(response, file, uri)
      limit = max_bytes
      length = Integer(response["Content-Length"], exception: false)
      raise Refused, "#{shown(uri)} is larger than #{limit} bytes" if length && length > limit

      written = 0
      response.read_body do |chunk|
        written += chunk.bytesize
        raise Refused, "#{shown(uri)} is larger than #{limit} bytes" if written > limit

        file.write(chunk)
      end
    end

    def verify_sniffed_type!(file)
      file.rewind
      sniffed = Marcel::MimeType.for(file)
      return if sniffed == OCTET_STREAM || declared_types.include?(sniffed)

      raise Refused, "the file's content looks like #{sniffed}, not a declared type"
    end
  end
end
