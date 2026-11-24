# frozen_string_literal: true

module Web
  module Company
    module Projects
      # A link puts a file on the open internet, so listing, minting and revoking are all for people who can write to
      # the project. A viewer sees none of it.
      class AssetLinksPolicy < Web::Company::ApplicationPolicy
        def index? = project_writable?
        def create? = project_writable?
        def destroy? = project_writable?
      end
    end
  end
end
