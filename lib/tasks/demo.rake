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
end
