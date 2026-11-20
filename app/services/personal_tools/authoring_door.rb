# frozen_string_literal: true

module PersonalTools
  # What every tool in front of a review gate shares: it can only propose (origin `builder`/`mcp`, never `web`), it
  # refuses a credential value in the text it is given, and it hands text written by someone else back labelled as data
  # (Authoring::ToolText).
  module AuthoringDoor
    InvalidInput = Class.new(StandardError)

    URL_OPTIONS = -> { { host: Settings.domain, protocol: Settings.protocol } }

    private

    def tool_origin = session&.aixle_builder? ? "builder" : "mcp"

    def proposal_door = { user: user, origin: tool_origin, session: session }

    def untrusted(text, max: Authoring::ToolText::LINE_MAX) = Authoring::ToolText.untrusted(text, max: max)

    def url_helpers = Rails.application.routes.url_helpers

    def checked_text(value, label, named: false)
      problem = Authoring::ToolText.credential_problem(value, label, named: named)
      raise InvalidInput, problem if problem
    end
  end
end
