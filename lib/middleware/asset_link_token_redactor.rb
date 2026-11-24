# frozen_string_literal: true

# A temporary link's token is a bearer credential that sits in the request path, and the path is logged by everything
# downstream: the "Started GET" line, lograge, Sentry's transaction and request URL, breadcrumbs. Filtering parameters
# does not reach the path, so the token is taken out of the environment before any of them runs. The controller reads it
# back from TOKEN_KEY; routing only needs the path to have a segment after /l/.
#
# It has to sit ahead of Rails::Rack::Logger and the Sentry middleware (config/application.rb inserts it first).
module Middleware
  class AssetLinkTokenRedactor
    PATH_KEYS = %w[PATH_INFO REQUEST_PATH REQUEST_URI ORIGINAL_FULLPATH].freeze
    TOKEN_KEY = "aixle.asset_link_token"
    TOKEN_PATH = %r{\A(?<prefix>[^/]*/l/)(?<token>[A-Za-z0-9_-]{43})(?=\z|[?#])}
    REDACTED = "redacted"

    def initialize(app)
      @app = app
    end

    def call(env)
      match = TOKEN_PATH.match(env["PATH_INFO"].to_s)
      if match
        env[TOKEN_KEY] = match[:token]
        PATH_KEYS.each do |key|
          env[key] = env[key].sub(match[:token], REDACTED) if env[key].is_a?(String)
        end
      end

      @app.call(env)
    end
  end
end
