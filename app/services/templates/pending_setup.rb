# frozen_string_literal: true

module Templates
  # What an install still needs before what it brought can be used: the open setup checklist items, and the OAuth 2.0
  # (authorization code) connectors it made that nobody has connected, which the checklist does not track.
  class PendingSetup
    Result = Data.define(:count, :connectors)

    def initialize(install, user:)
      @install = install
      @user = user
    end

    def call
      items = SetupChecklist.new(@install, user: @user).refresh!.items
      waiting = items.count { |item| %w[pending failed].include?(item.status) }
      unconnected = ApiConnector.where(template_install_id: @install.id).order(:name).select { |connector| Rest::OauthTokens.needs_connection?(connector) }
      Result.new(count: waiting + unconnected.size, connectors: unconnected)
    end
  end
end
