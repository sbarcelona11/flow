# frozen_string_literal: true

module Nodes
  # The state of the app connection behind a REST block, for the canvas to show next to the block. Reads this project's
  # own connector only and never a token or a secret.
  module Connection
    module_function

    def for(project, manifest, user:)
      uses = manifest.uses
      return unless uses.is_a?(Hash) && uses["transport"] == "rest"

      connector = connector_of(project, manifest, uses)
      return unless connector

      state = state_of(project, connector)
      { connector_id: connector.id, connector_name: connector.name, state: state,
        connect_path: connect_path(project, connector, user, state) }
    end

    def connector_of(project, manifest, uses)
      bound = ModuleDefinition.for_project(project)
                              .find_by(kind: "block", namespace: manifest.namespace, slug: manifest.slug, version: manifest.version)
                              &.bound_connection
      return bound if bound.is_a?(ApiConnector) && bound.scope_type == "Project" && bound.scope_id == project.id

      ApiConnector.for_project(project).find_by(name: uses["connection"])
    end

    def state_of(project, connector)
      return "waiting_review" unless connector.connectable? && connector.enabled?
      return "needs_secret" if missing_secret?(project, connector)
      return "needs_connection" if Rest::OauthTokens.needs_connection?(connector)

      "connected"
    end

    def missing_secret?(project, connector)
      names = Packages::ConnectorRules.secret_names(connector.auth_type, connector.auth_config)
      return true if names.any? { |name| !ConfigItem.for_project(project).exists?(name: name) }

      Rest::OauthSettings.new(connector).client_spec if connector.auth_type == "oauth2"
      false
    rescue Rest::OauthSettings::MissingClient
      true
    end

    def connect_path(project, connector, user, state)
      return unless state == "needs_connection" && user && ApiConnectors::ConnectPermission.allowed?(user, project, connector)

      Rails.application.routes.url_helpers.oauth_api_connector_connect_path(connector.id)
    end
  end
end
