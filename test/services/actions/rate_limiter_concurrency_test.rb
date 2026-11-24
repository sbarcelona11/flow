# frozen_string_literal: true

require "test_helper"

module Actions
  class RateLimiterConcurrencyTest < ActiveSupport::TestCase
    self.use_transactional_tests = false

    test "connections racing for the last slot get exactly one" do
      key = "race:#{SecureRandom.hex(4)}"
      limit = Connectors::RateLimit.new(key: key, requests: 1, per_seconds: 3600, concurrency: nil)
      gate = Queue.new
      threads = 6.times.map do
        Thread.new do
          gate.pop
          ActiveRecord::Base.connection_pool.with_connection { RateLimiter.acquire(limit) }
        end
      end
      6.times { gate << true }

      assert_equal [ true ], threads.map(&:value).select { |granted| granted }
      assert_equal [ 1 ], RateLimitWindow.where(key: key).pluck(:count)
    ensure
      threads&.each(&:join)
      RateLimitWindow.where(key: key).delete_all
    end

    test "connections racing for the last concurrency slot get exactly one" do
      key = "race-conc:#{SecureRandom.hex(4)}"
      limit = Connectors::RateLimit.new(key: key, requests: 100, per_seconds: 3600, concurrency: 1)
      run = create(:workflow_run, :running)
      jobs = 4.times.map { create(:action_job, step_run: create(:step_run, workflow_run: run, step: create(:step, workflow: run.workflow))) }
      gate = Queue.new
      threads = jobs.map do |job|
        Thread.new do
          gate.pop
          ActiveRecord::Base.connection_pool.with_connection do
            # The real path: the slot and the processing job commit together.
            ActiveRecord::Base.transaction do
              RateLimiter.acquire(limit).tap do |granted|
                sleep 0.2 # the rest of the attempt, which widens the window a missing lock would leave open
                ActionJob.find(job.id).update!(state: "processing", rate_limit_key: key) if granted
              end
            end
          end
        end
      end
      4.times { gate << true }

      assert_equal 1, threads.map(&:value).count(true)
      assert_equal 1, ActionJob.where(rate_limit_key: key, state: "processing").count
    ensure
      threads&.each(&:join)
      ActionJob.where(id: jobs.map(&:id)).delete_all if jobs
      RateLimitWindow.where(key: key).delete_all
      if run
        project = run.project
        company = project.company
        StepRun.where(workflow_run_id: run.id).delete_all
        run.delete
        run.workflow.steps.delete_all
        run.workflow.delete
        project.delete
        users = [ run.user, project.owner ].compact.uniq
        CompanyMembership.where(company_id: company.id).delete_all
        UserIdentity.where(user_id: users.map(&:id)).delete_all
        UserSession.where(user_id: users.map(&:id)).delete_all
        users.each(&:delete)
        CompanyAuthPolicy.where(company_id: company.id).delete_all
        IdentityProvider.where(company_id: company.id).delete_all
        company.delete
      end
    end
  end
end
