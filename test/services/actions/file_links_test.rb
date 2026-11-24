# frozen_string_literal: true

require "test_helper"

module Actions
  class FileLinksTest < ActiveSupport::TestCase
    setup do
      @company = create(:company)
      @user = create(:user, company: @company)
      @project = create(:project, company: @company, owner: @user)
      @workflow = create(:workflow, scope: @project, name: "Launch")
      @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
      @producer = create(:step, workflow: @workflow, name: "Render")
    end

    def link(token = "{{asset:1}}", **options) = { "$link" => token }.merge(options.stringify_keys)

    def errors(link) = FileLinks.errors({ "media_url" => link })

    def produce(name = "image.png")
      producer_run = create(:step_run, :completed, workflow_run: @run, step: @producer)
      OutputWriter.write!(step_run: producer_run, name: name, payload: "bytes")
    end

    test "a link names one whole reference, an allowed option set and a lifetime in range" do
      assert_empty errors(link("{{output:12:image.png}}", ttl_seconds: 3600, purpose: "Post"))
      assert_empty errors(link("{{asset:3}}"))
      assert_empty errors(link("{{asset:3}}", ttl_seconds: 60))
      assert_empty errors(link("{{asset:3}}", ttl_seconds: 7.days.to_i))
    end

    test "an extra key, a lifetime out of range, a bad purpose or a token inside a longer string is invalid" do
      assert_not_empty errors(link("{{asset:3}}", extra: 1))
      assert_not_empty errors(link("{{asset:3}}", ttl_seconds: 8.days.to_i))
      assert_not_empty errors(link("{{asset:3}}", ttl_seconds: 59))
      assert_not_empty errors(link("{{asset:3}}", ttl_seconds: "3600"))
      assert_not_empty errors(link("{{asset:3}}", purpose: "x" * 101))
      assert_not_empty errors(link("see {{asset:3}}"))
      assert_not_empty errors(link("{{asset:3}}{{asset:4}}"))
      assert_not_empty errors(link("{{step:3}}"))
      assert_not_empty errors(link(5))
      assert_not_empty errors({ "$link" => nil })
    end

    test "more than ten links in one action is invalid" do
      many = (1..11).to_h { |i| [ "u#{i}", link ] }

      assert_equal [ "arguments can hold at most 10 file links" ], FileLinks.errors(many)
    end

    test "references lists the tokens of every link, nested or not" do
      refs = FileLinks.references({ "a" => link("{{asset:3}}"), "b" => [ { "c" => link("{{output:12:image.png}}") } ] })

      assert_equal [ "{{asset:3}}", "{{output:12:image.png}}" ], refs.map(&:text)
    end

    test "OutputInputs does not read the strings of a link" do
      args = { "a" => link("{{output:12:image.png}}", purpose: "{{output:13:x.md}}"), "b" => "{{output:14:y.md}}" }

      assert_equal [ "{{output:14:y.md}}" ], OutputInputs.references(args).map(&:text)
    end

    test "prepare swaps each link for a placeholder and mints nothing" do
      produce
      asset = create(:asset, scope: @project, created_by: @user)
      args = { "a" => link("{{output:#{@producer.id}:image.png}}", ttl_seconds: 120), "b" => [ link("{{asset:#{asset.id}}}") ], "c" => "x" }

      prepared, pending = assert_no_difference("AssetLink.count") { FileLinks.prepare(args, workflow_run: @run, project: @project) }

      assert_equal({ "a" => "https://#{Settings.domain}/l/pending-1", "b" => [ "https://#{Settings.domain}/l/pending-2" ], "c" => "x" }, prepared)
      assert_equal [ 120, nil ], pending.map(&:ttl)
      assert_equal [ WorkflowRunAsset, Asset ], pending.map { |entry| entry.target.class }
    end

    test "prepare refuses a link whose shape is invalid, so a malformed lifetime never reaches the mint" do
      assert_raises(FileLinks::Invalid) do
        FileLinks.prepare({ "a" => link("{{asset:1}}", ttl_seconds: "soon") }, workflow_run: @run, project: @project)
      end
    end

    test "prepare refuses an output the run never wrote and an asset outside the project" do
      error = assert_raises(Arguments::Unavailable) do
        FileLinks.prepare({ "a" => link("{{output:#{@producer.id}:image.png}}") }, workflow_run: @run, project: @project)
      end
      assert_equal "the step hasn't completed in this run", error.reason

      foreign = create(:asset, scope: create(:project, :standalone), created_by: @user)
      error = assert_raises(Arguments::Unavailable) do
        FileLinks.prepare({ "a" => link("{{asset:#{foreign.id}}}") }, workflow_run: @run, project: @project)
      end
      assert_match(/not an active file of this project/, error.reason)
    end

    test "mint swaps the placeholder for a live URL, defaulting the purpose and the creator" do
      produce
      step_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow, name: "Publish"))
      prepared, pending = FileLinks.prepare({ "a" => link("{{output:#{@producer.id}:image.png}}") }, workflow_run: @run, project: @project)

      minted = FileLinks.mint!(prepared, pending, step_run: step_run)

      assert_match(%r{/l/[A-Za-z0-9_-]{43}\z}, minted["a"])
      link = AssetLink.sole
      assert_equal [ "Launch · Publish", @user.id, step_run.id ], [ link.purpose, link.created_by_id, link.step_run_id ]
      assert_equal AssetLink::DEFAULT_TTL.to_i, (link.expires_at - link.created_at).round
    end

    test "mint clamps a lifetime again" do
      produce
      step_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow))
      _, pending = FileLinks.prepare({ "a" => link("{{output:#{@producer.id}:image.png}}") }, workflow_run: @run, project: @project)

      FileLinks.mint!({ "a" => "x" }, [ pending.first.with(ttl: 5) ], step_run: step_run)

      assert_equal AssetLink::MIN_TTL.to_i, (AssetLink.sole.expires_at - AssetLink.sole.created_at).round
    end
  end
end
