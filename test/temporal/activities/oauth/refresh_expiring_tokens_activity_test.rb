# frozen_string_literal: true

require "test_helper"

module Activities
  module Oauth
    # Runs the real activity through the SDK's serverless ActivityEnvironment
    # (docs/testing.md §2). The DB scope (OauthCredential.refresh_due) and the
    # refresh itself (Oauth::TokenService.refresh_credential) are boundaries owned
    # by other builders, so they are stubbed here — this test pins the activity's
    # own behavior: count aggregation, per-record rescue, and the return shape.
    class RefreshExpiringTokensActivityTest < ActiveSupport::TestCase
      def cred_double(id:, status:)
        c = stub(id: id, provider: "mcp:host", refresh_error: "boom")
        ::Oauth::TokenService.stubs(:refresh_credential).with(c).returns(status)
        c
      end

      def stub_due(records)
        records.define_singleton_method(:find_each) { |&blk| each(&blk) }
        ::OauthCredential.stubs(:refresh_due)
          .with(RefreshExpiringTokensActivity::REFRESH_WINDOW)
          .returns(records)
      end

      test "aggregates counts across refreshed / not_needed / error outcomes" do
        stub_due([
          cred_double(id: 1, status: :refreshed),
          cred_double(id: 2, status: :not_needed),
          cred_double(id: 3, status: :error)
        ])

        result = run_activity(RefreshExpiringTokensActivity)

        assert_equal 1, result[:refreshed]
        assert_equal 1, result[:not_needed]
        assert_equal 1, result[:errors]
      end

      test "per-record rescue keeps the batch going when one credential raises" do
        bad = stub(id: 9, provider: "mcp:host", refresh_error: nil)
        ::Oauth::TokenService.stubs(:refresh_credential).with(bad).raises(StandardError.new("kaboom"))
        good = cred_double(id: 10, status: :refreshed)

        stub_due([ bad, good ])

        result = run_activity(RefreshExpiringTokensActivity)

        assert_equal 1, result[:refreshed]
        assert_equal 1, result[:errors]
        assert_equal 0, result[:not_needed]
      end

      test "returns zero counts when nothing is due" do
        stub_due([])

        result = run_activity(RefreshExpiringTokensActivity)

        assert_equal({ refreshed: 0, not_needed: 0, errors: 0 }, result)
      end

      test "the sweep refreshes a due connector credential and skips client credentials" do
        resolve_hosts_publicly!
        project = create(:project, :standalone)
        create(:config_item, name: "CRM_CLIENT_ID", value: "cid-1", scope: project)
        auth_config = { "flow" => "authorization_code", "token_url" => "https://auth.example.com/token",
                        "authorization_url" => "https://auth.example.com/authorize", "client_id_item" => "CRM_CLIENT_ID" }
        due = create(:api_connector, scope: project, auth_type: "oauth2", auth_config: auth_config)
        machine = create(:api_connector, scope: project, auth_type: "oauth2",
                                         auth_config: auth_config.slice("token_url", "client_id_item").merge("flow" => "client_credentials", "client_secret_item" => "CRM_CLIENT_ID"))
        due_cred = create(:oauth_credential, :for_connector, api_connector: due, expires_at: 1.minute.from_now)
        create(:oauth_credential, :for_connector, api_connector: machine, grant_type: "client_credentials", expires_at: 1.minute.from_now)
        provider = FakeOauth2Provider.new(token_url: "https://auth.example.com/token").install!
        provider.issue(access_token: "swept-token", refresh_token: "swept-refresh")

        result = run_activity(RefreshExpiringTokensActivity)

        assert_equal({ refreshed: 1, not_needed: 0, errors: 0 }, result)
        assert_equal "swept-token", due_cred.reload.access_token
        assert_equal 1, provider.token_requests.size
      end
    end
  end
end
