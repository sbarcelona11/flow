# frozen_string_literal: true

module Oauth
  module Callback
    module_function

    def redirect_uri
      "#{Settings.protocol}://#{Settings.domain}/oauth/callback"
    end
  end
end
