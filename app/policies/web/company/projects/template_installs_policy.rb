# frozen_string_literal: true

module Web
  module Company
    module Projects
      # A template install's checklist page: anyone who can see the project. Approving what the install waits for is a
      # review, so it needs what every review needs.
      class TemplateInstallsPolicy < Web::Company::ApplicationPolicy
        def show? = project_accessible?
        def approve? = AuthoringReviewPolicy.new(context, :authoring_review).approve?
      end
    end
  end
end
