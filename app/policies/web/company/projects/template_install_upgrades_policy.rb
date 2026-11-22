# frozen_string_literal: true

module Web
  module Company
    module Projects
      # Upgrading an install re-approves what it changes, so seeing the plan and applying it need what every review needs.
      class TemplateInstallUpgradesPolicy < Web::Company::ApplicationPolicy
        def new? = reviewer?
        def create? = reviewer?

        private

        def reviewer? = AuthoringReviewPolicy.new(context, :authoring_review).approve?
      end
    end
  end
end
