# frozen_string_literal: true

module ApiConnectors
  # Who may send a project's REST connector through its provider's consent page: the OAuth controller and the
  # canvas's Connect button read the same rule.
  module ConnectPermission
    module_function

    def allowed?(user, project, connector)
      context = ProjectContext.new(user, {}, project: project)
      Web::Company::Projects::ApiConnectorsPolicy.new(context, connector).update? ||
        Web::Company::Projects::IntegrationsPolicy.new(context, project).create?
    end
  end
end
