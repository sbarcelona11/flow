# frozen_string_literal: true

module Actions
  # The workflow passes `started["tool_result_id"]` through unchanged, so an async REST action puts its job here.
  module JobHandle
    PREFIX = "action_job:"
    JOB = /\Aaction_job:(\d+)\z/
    DIGITS = /\A\d+\z/

    def self.encode(job) = "#{PREFIX}#{job.id}"

    def self.decode(value)
      case value
      when Integer then [ :tool_result, value ]
      when DIGITS then [ :tool_result, value.to_i ]
      when JOB then [ :action_job, Regexp.last_match(1).to_i ]
      else raise ArgumentError, "not an action handle: #{value.inspect}"
      end
    end
  end
end
