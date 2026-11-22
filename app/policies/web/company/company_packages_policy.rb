# frozen_string_literal: true

module Web
  module Company
    class CompanyPackagesPolicy < ApplicationPolicy
      def index? = member? && feature?
      def show? = index?
      def withdraw? = index? && !read_only?
      def revoke? = withdraw?

      # Who may take a published version out of circulation: a company admin, or the member who published it.
      def manage?(version)
        withdraw? && version.company_id == context.company&.id && (admin? || version.published_by_id == current_user&.id)
      end

      private

      def member? = membership.present?

      def feature? = context.company.present? && Feature.enabled?(:workflow_action_steps, company: context.company)
    end
  end
end
