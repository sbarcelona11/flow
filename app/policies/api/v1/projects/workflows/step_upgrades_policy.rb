# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Workflows
        class StepUpgradesPolicy < Web::Company::ApplicationPolicy
          def create? = project_writable?
        end
      end
    end
  end
end
