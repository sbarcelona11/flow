# frozen_string_literal: true

module Rest
  # Reads what a provider answered to an asynchronous operation's submit and status calls. The answers are untrusted:
  # the handle ends up in a URL path, so only a plain token is ever accepted.
  module AsyncResponse
    HANDLE_FORMAT = /\A[A-Za-z0-9._~-]{1,200}\z/
    TRANSIENT_STATUSES = [ 408, 425, 429 ].freeze
    ERROR_EXCERPT = 500

    module_function

    def handle_format?(value) = value.is_a?(String) && value.match?(HANDLE_FORMAT) && !value.match?(/\A\.+\z/)

    def handle(result, async_config, connector)
      return unless result.ok?

      config = Packages::AsyncRules.section(async_config, "handle")
      raw = if config["body_path"]
              dig(result.structured, config["body_path"])
      elsif config["header"]
        from_header(result.headers.to_h[config["header"].to_s.downcase], connector)
      end
      text = raw.is_a?(Integer) ? raw.to_s : raw
      text if handle_format?(text)
    end

    def job_status(result, async_config)
      status = Packages::AsyncRules.section(async_config, "status")
      return unreadable(result) unless result.ok?

      body = result.structured
      return transient("#{result.error || 'The status answer'} had no readable body") unless body.is_a?(Hash) || body.is_a?(Array)

      state = dig(body, status["state_path"].to_s)
      return transient("The status answer had no state") if state.nil? || state.is_a?(Hash) || state.is_a?(Array)

      state = state.to_s
      if Array(status["done_values"]).map(&:to_s).include?(state) then done(body, async_config)
      elsif Array(status["failed_values"]).map(&:to_s).include?(state) then failed(body, status, result)
      else Connectors::JobStatus.new(state: "running")
      end
    end

    def dig(value, path)
      path.to_s.split(".").reduce(value) do |current, segment|
        case current
        when Hash then current[segment]
        when Array then segment.match?(/\A\d+\z/) ? current[segment.to_i] : nil
        end
      end
    end

    def from_header(value, connector)
      return if value.blank?
      return value unless value.include?("/")

      uri = URI.parse(value)
      return unless uri.host.nil? || (uri.scheme == "https" && uri.host.casecmp?(connector.host.to_s))

      uri.path.to_s.split("/").reject(&:empty?).last
    rescue URI::Error
      nil
    end

    def unreadable(result)
      code = result.status
      if code.nil? || TRANSIENT_STATUSES.include?(code) || code >= 500
        transient(result.error)
      else
        Connectors::JobStatus.new(state: "failed", error: result.error)
      end
    end

    def transient(message) = Connectors::JobStatus.new(state: "running", transient: true, error: message)

    def done(body, async_config)
      config = Packages::AsyncRules.section(async_config, "result")
      inline = config["result_path"] ? dig(body, config["result_path"]) : nil
      Connectors::JobStatus.new(state: "done", result: inline, reported_cost_cents: cost(body, config),
                                file: config["result_url_path"].present?)
    end

    def failed(body, status, result)
      message = status["error_path"] ? dig(body, status["error_path"]) : nil
      message = message.is_a?(String) ? message : message&.to_json
      message = result.redactor&.call(message.to_s) || message.to_s
      Connectors::JobStatus.new(state: "failed", error: message.strip[0, ERROR_EXCERPT].presence || "The provider reported that the job failed")
    end

    def cost(body, config)
      return unless config["cost_path"]

      units = dig(body, config["cost_path"])
      units = Float(units, exception: false) if units.is_a?(String)
      return unless units.is_a?(Numeric) && units.finite? && units >= 0

      [ (units * (Integer(config["cost_multiplier"] || 1, exception: false) || 1)).round, Budgets::MAX_CENTS ].min
    end
  end
end
