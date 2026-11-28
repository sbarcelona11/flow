# frozen_string_literal: true

module Api
  module V1
    module Projects
      class BlocksPolicy < Api::V1::ApplicationPolicy
        def index? = project_accessible?
        def company? = project_accessible?
        def aixle? = project_accessible?
        def diff? = project_accessible?
        def port_check? = project_writable?
        def expand? = project_writable?
      end
    end
  end
end
