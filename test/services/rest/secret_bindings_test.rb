# frozen_string_literal: true

require "test_helper"

module Rest
  class SecretBindingsTest < ActiveSupport::TestCase
    test "names each Config Item next to the host it is sent to" do
      assert_equal [ "STRIPE_KEY → api.example.com" ],
                   SecretBindings.for(auth_config: { "config_item_name" => "STRIPE_KEY" }, base_url: "https://API.example.com./v1")
    end

    test "lists the user and password items of basic auth once each" do
      bindings = SecretBindings.for(auth_config: { "username_item" => "U", "password_item" => "P" }, base_url: "https://h.example.com")

      assert_equal [ "U → h.example.com", "P → h.example.com" ], bindings
    end

    test "oauth2 client items go to the token host" do
      config = { "flow" => "client_credentials", "token_url" => "https://auth.example.com/token", "client_id_item" => "CID",
                 "client_secret_item" => "CSECRET" }

      assert_equal [ "CID → auth.example.com", "CSECRET → auth.example.com" ],
                   SecretBindings.for(auth_config: config, base_url: "https://api.example.com")
      assert_equal "auth.example.com", SecretBindings.destination("client_id_item", auth_config: config, base_url: "https://api.example.com")
      assert_equal "api.example.com", SecretBindings.destination("config_item_name", auth_config: config, base_url: "https://api.example.com")
    end

    test "has nothing to say without a secret or a readable host" do
      assert_empty SecretBindings.for(auth_config: {}, base_url: "https://h.example.com")
      assert_empty SecretBindings.for(auth_config: { "config_item_name" => "K" }, base_url: "not a url")
      assert_empty SecretBindings.for(auth_config: nil, base_url: nil)
    end
  end
end
