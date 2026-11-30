# frozen_string_literal: true

module Templates
  class PendingSetup
    Result = Data.define(:count, :connectors)

    def initialize(install, user:)
      @install = install
      @user = user
    end

    def call
      open = SetupChecklist.new(@install, user: @user).refresh!.items.select { |item| %w[pending failed].include?(item.status) }
      ids = open.select { |item| item.kind == "connect" }.filter_map { |item| item.detail["connector_id"] }
      Result.new(count: open.size, connectors: ApiConnector.where(id: ids).order(:name).to_a)
    end
  end
end
