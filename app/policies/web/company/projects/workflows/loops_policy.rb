# frozen_string_literal: true

module Web
  module Company
    module Projects
      module Workflows
        class LoopsPolicy < Web::Company::ApplicationPolicy
          def preview? = project_writable?
          def create? = project_writable?
        end
      end
    end
  end
end
