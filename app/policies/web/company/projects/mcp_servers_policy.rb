# frozen_string_literal: true

module Web
  module Company
    module Projects
      class MCPServersPolicy < Web::Company::ApplicationPolicy
        def index? = project_accessible?
        def create? = project_writable?
        def update? = project_writable?
        def destroy? = project_writable?

        # Both member actions change what an installed server serves — the
        # connector version it runs, or the tool baseline it is trusted at — so
        # they are writes, same as #update.
        def update_connector? = project_writable?
        def connector_update? = project_writable?
        def accept_tool_drift? = project_writable?
        def refresh_tools? = project_writable?
        def review? = project_accessible?
        def approve? = review_policy.approve?
        def reject? = review_policy.reject?

        private

        def review_policy = AuthoringReviewPolicy.new(context, :authoring_review)
      end
    end
  end
end
