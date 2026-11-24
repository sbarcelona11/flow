# frozen_string_literal: true

require "test_helper"

module Activities
  module Templates
    class SyncCatalogActivityTest < ActiveSupport::TestCase
      class ExplodingRepository
        def head_sha = raise("boom at /app/secret/path.rb:12")
      end

      def builtin_repo
        FakeTemplatesRepository.new.add_template_dir(Rails.root.join("test/fixtures/files/templates/dev-team-sdlc"))
      end

      def partner_repo(namespace, slug)
        repo = FakeTemplatesRepository.new
        repo.put("namespaces.yaml", "[]")
        repo.add_package(api_package(slug, namespace: namespace, version: 1)).commit!
      end

      def serve(repo, source = nil)
        if source
          ::Templates::RepositoryClient.stubs(:new).with(repository: source.repository, branch: source.branch).returns(repo)
        else
          ::Templates::RepositoryClient.stubs(:new).with.returns(repo)
        end
      end

      test "mirrors the repository and reports what it did" do
        repo = builtin_repo
        serve(repo)

        result = run_activity(SyncCatalogActivity)

        assert_equal repo.head_sha, result[:commit_sha]
        assert_equal 1, result[:upserted]
        assert_equal [], result[:skipped]
        assert_equal [], result[:sources]
        assert CatalogTemplate.exists?(slug: "dev-team-sdlc")
      end

      test "mirrors every active source after the built-in one and lists each result" do
        one = CatalogSource.create!(namespace: "alpha", repository: "alpha-corp/pack", review_required: false)
        two = CatalogSource.create!(namespace: "beta", repository: "beta-corp/pack", review_required: false)
        CatalogSource.create!(namespace: "gamma", repository: "gamma-corp/pack", status: "suspended", suspension_reason: "abuse")
        repo_one = partner_repo("alpha", "billing")
        repo_two = partner_repo("beta", "invoices")
        serve(builtin_repo)
        serve(repo_one, one)
        serve(repo_two, two)

        result = run_activity(SyncCatalogActivity)

        assert_equal 1, result[:upserted]
        assert_equal [ "alpha", "beta" ], result[:sources].pluck(:namespace)
        assert_equal [ repo_one.head_sha, repo_two.head_sha ], result[:sources].pluck(:commit_sha)
        assert_equal [ 1, 1 ], result[:sources].pluck(:upserted)
        assert_equal [ [], [] ], result[:sources].pluck(:skipped)
        assert_equal [ nil, nil ], result[:sources].pluck(:error)
        assert CatalogTemplate.exists?(namespace: "alpha", slug: "billing")
        assert CatalogTemplate.exists?(namespace: "beta", slug: "invoices")
      end

      test "sources are synced oldest first, never-synced ones before all" do
        recent = CatalogSource.create!(namespace: "alpha", repository: "alpha-corp/pack", review_required: false, last_synced_at: 1.minute.ago)
        stale = CatalogSource.create!(namespace: "beta", repository: "beta-corp/pack", review_required: false, last_synced_at: 1.day.ago)
        fresh = CatalogSource.create!(namespace: "gamma", repository: "gamma-corp/pack", review_required: false)
        serve(builtin_repo)
        [ [ "alpha", recent ], [ "beta", stale ], [ "gamma", fresh ] ].each { |namespace, source| serve(partner_repo(namespace, "billing"), source) }

        result = run_activity(SyncCatalogActivity)

        assert_equal %w[gamma beta alpha], result[:sources].pluck(:namespace)
      end

      test "no new source is started once the time budget is spent, and the rest are reported as not attempted" do
        first = CatalogSource.create!(namespace: "alpha", repository: "alpha-corp/pack", review_required: false)
        second = CatalogSource.create!(namespace: "beta", repository: "beta-corp/pack", review_required: false, last_error: "old failure")
        serve(builtin_repo)
        serve(partner_repo("alpha", "billing"), first)
        now = -6
        clock = -> { now += 6 }

        result = run_activity(SyncCatalogActivity.new(time_budget: 10, clock: clock))

        synced, skipped = result[:sources]
        assert_nil synced[:error]
        assert_equal [ "beta", "not attempted: time budget" ], [ skipped[:namespace], skipped[:error] ]
        assert_equal "old failure", second.reload.last_error
        assert_nil second.last_synced_at
      end

      test "a source that fails unexpectedly is recorded and leaves the others synced" do
        broken = CatalogSource.create!(namespace: "alpha", repository: "alpha-corp/pack", review_required: false)
        fine = CatalogSource.create!(namespace: "beta", repository: "beta-corp/pack", review_required: false)
        serve(builtin_repo)
        serve(ExplodingRepository.new, broken)
        serve(partner_repo("beta", "invoices"), fine)

        result = run_activity(SyncCatalogActivity)

        failed, synced = result[:sources]
        assert_equal [ "alpha", "beta" ], [ failed[:namespace], synced[:namespace] ]
        assert_match(/boom/, failed[:error])
        assert_nil failed[:commit_sha]
        assert_nil synced[:error]
        assert_equal failed[:error], broken.reload.last_error
        assert CatalogTemplate.exists?(namespace: "beta", slug: "invoices")
        assert_nil fine.reload.last_error
      end
    end
  end
end
