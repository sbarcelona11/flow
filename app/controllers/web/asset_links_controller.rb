# frozen_string_literal: true

module Web
  # Serves one file's raw bytes at a temporary link (AssetLink), to anyone holding the URL, with no session and no
  # cookies. The bytes are untrusted, so the response is sandboxed like /share/:token/raw.
  #
  # Every way a link can be dead (unknown, malformed, expired, revoked, its file deleted) answers with the same
  # empty 404, headers included, so a probe learns nothing about which tokens ever existed.
  class AssetLinksController < ActionController::API
    # Per address, then per link: a social network's fetcher retries, a scraper walks tokens.
    rate_limit to: 60, within: 1.minute, by: -> { request.remote_ip }, name: "ip", with: -> { head :too_many_requests }
    rate_limit to: 300, within: 1.hour, by: -> { Digest::SHA256.hexdigest(params[:token].to_s) }, name: "link",
               with: -> { head :too_many_requests }

    before_action :serve_no_session
    before_action :set_safety_headers

    def show
      link = AssetLink.find_live(params[:token])
      served = link&.serve_attributes
      return head(:not_found) unless served

      status, headers, body = served[:file].to_rack_response(
        type: served[:type], disposition: "inline", filename: served[:filename], range: request.headers["Range"]
      )
      link.record_fetch!(ip: request.remote_ip)
      headers.each { |name, value| response.headers[name] = value }
      self.status = status
      self.response_body = body
    rescue Shrine::FileNotFound, Errno::ENOENT
      head :not_found
    end

    private

    def serve_no_session
      request.session_options[:skip] = true
    end

    def set_safety_headers
      response.set_header("Content-Security-Policy", "sandbox")
      response.set_header("X-Content-Type-Options", "nosniff")
      response.set_header("Cache-Control", "private, no-store")
      response.set_header("Referrer-Policy", "no-referrer")
      response.set_header("X-Robots-Tag", "noindex")
    end
  end
end
