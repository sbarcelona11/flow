# frozen_string_literal: true

namespace :demo do
  desc "Load the pilot demo workflows (simulated data, no connectors) into PROJECT_ID, or Demo Alpha. Development and test only."
  task pilots: :environment do
    workflows = Demo::PilotWorkflows.load!(project_id: ENV["PROJECT_ID"].presence)
    workflows.each do |workflow|
      puts "#{workflow.id}\t#{workflow.name}\tv#{workflow.current_version_number}\t#{Demo::PilotWorkflows.builder_url(workflow)}"
    end
  rescue Demo::PilotWorkflows::Refused => e
    abort e.message
  end

  desc "Load a test REST connector (JSONPlaceholder, a public API, no sign-in) into PROJECT_ID, or Demo Alpha, waiting for your review. Development and test only."
  task test_connector: :environment do
    connector = Demo::TestConnector.load!(project_id: ENV["PROJECT_ID"].presence)
    puts "#{connector.id}\t#{connector.name}\t#{connector.review_state}\t#{connector.api_operations.order(:name).map(&:name).join(", ")}"
    puts "Connector page: #{Demo::TestConnector.connector_url(connector.scope)}"
    puts "Blocks page: #{Demo::TestConnector.blocks_url(connector.scope)}"
    puts "Next: open the connector page, review and approve it (Approve and enable), then go to Blocks -> New block."
  rescue Demo::TestConnector::Refused => e
    abort e.message
  end
end
