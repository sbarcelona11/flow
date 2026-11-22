# frozen_string_literal: true

module Web
  module Company
    module Projects
      # Publishing hands a package to every member of the company, so it needs the person's own live web session (an
      # impersonated one or a token never publishes), a writer of the source project and the REST/blocks feature.
      class PackagePublicationsPolicy < Web::Company::ApplicationPolicy
        def new? = project_writable? && feature?
        def create? = new? && AuthoringReviewPolicy.new(context, :authoring_review).approve?

        private

        def feature?
          project.present? && Feature.enabled?(:workflow_action_steps, company: project.company)
        end
      end
    end
  end
end
