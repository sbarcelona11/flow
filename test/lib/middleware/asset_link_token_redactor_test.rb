# frozen_string_literal: true

require "test_helper"

class Middleware::AssetLinkTokenRedactorTest < ActiveSupport::TestCase
  TOKEN = "a" * 43

  def call(path, **extra)
    seen = nil
    app = ->(env) { seen = env.slice(*Middleware::AssetLinkTokenRedactor::PATH_KEYS, Middleware::AssetLinkTokenRedactor::TOKEN_KEY); [ 200, {}, [] ] }
    env = Middleware::AssetLinkTokenRedactor::PATH_KEYS.to_h { |key| [ key, path ] }.merge(extra)
    Middleware::AssetLinkTokenRedactor.new(app).call(env)
    seen
  end

  test "the token leaves every path the rest of the stack could log, and is kept for the controller" do
    seen = call("/l/#{TOKEN}")

    assert_equal "/l/redacted", seen["PATH_INFO"]
    assert_equal [ "/l/redacted" ], seen.except(Middleware::AssetLinkTokenRedactor::TOKEN_KEY).values.uniq
    assert_equal TOKEN, seen[Middleware::AssetLinkTokenRedactor::TOKEN_KEY]
  end

  test "a query string is kept out of the way too" do
    seen = call("/l/#{TOKEN}?utm=1")

    assert_not_includes seen.except(Middleware::AssetLinkTokenRedactor::TOKEN_KEY).values.join, TOKEN
  end

  test "any other path, and a path that is not a token, is left alone" do
    [ "/company/projects", "/l/short", "/l/#{TOKEN}extra", "/share/#{TOKEN}" ].each do |path|
      seen = call(path)

      assert_equal path, seen["PATH_INFO"]
      assert_nil seen[Middleware::AssetLinkTokenRedactor::TOKEN_KEY]
    end
  end
end
