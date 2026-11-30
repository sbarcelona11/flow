# frozen_string_literal: true

module Api
  module V1
    module Projects
      class NodesController < ApplicationController
        requires_feature :workflow_action_steps

        # @summary Every node the builder can place in this project
        def index
          render json: { nodes: Nodes::Contract.for_project(current_project, user: current_user).map { |node| NodeResource.new(node).to_h } }
        end
      end
    end
  end
end
