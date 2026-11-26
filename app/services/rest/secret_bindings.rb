# frozen_string_literal: true

module Rest
  # "STRIPE_KEY → api.example.com": which Config Item a connector sends to which host. Names and hosts only, never a value.
  # The same line is what a reviewer is shown and what a setup request must repeat back.
  module SecretBindings
    CONFIG_ITEM_KEYS = %w[config_item_name username_item password_item client_id_item client_secret_item].freeze

    TOKEN_HOST_KEYS = %w[client_id_item client_secret_item].freeze

    def self.for(auth_config:, base_url:)
      return [] unless auth_config.is_a?(Hash) && host_of(base_url).present?

      CONFIG_ITEM_KEYS.filter_map do |key|
        name = auth_config[key]
        host = destination(key, auth_config: auth_config, base_url: base_url)
        "#{name} → #{host}" if name.is_a?(String) && host.present?
      end.uniq
    end

    # The OAuth client items go to the token endpoint, every other item to the API itself.
    def self.destination(key, auth_config:, base_url:)
      host_of(TOKEN_HOST_KEYS.include?(key) ? auth_config.to_h["token_url"] : base_url)
    end

    def self.host_of(url)
      URI.parse(url.to_s).host.to_s.downcase.chomp(".")
    rescue URI::InvalidURIError
      ""
    end
  end
end
