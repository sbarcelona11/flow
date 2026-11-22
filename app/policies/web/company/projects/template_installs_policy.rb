# frozen_string_literal: true

module Web
  module Company
    module Projects
      # A template install's checklist page: anyone who can see the project. Approving what the install waits for is a
      # review, so it needs what every review needs, and so does removing what a review let in.
      class TemplateInstallsPolicy < Web::Company::ApplicationPolicy
        def show? = project_accessible?
        def approve? = AuthoringReviewPolicy.new(context, :authoring_review).approve?
        def destroy? = approve?
      end
    end
  end
end
