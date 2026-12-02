# frozen_string_literal: true

require "test_helper"

class Workflows::ApprovalReviewTest < ActiveSupport::TestCase
  ASSET_URL = ->(run, asset) { "/runs/#{run.id}/assets/#{asset.id}" }

  setup do
    @company = create(:company)
    @admin = create(:user, :admin, company: @company)
    @owner = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @owner)
    inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ]
    @body = create(:workflow, scope: @project, name: "Per item", config: { "inputs" => inputs })
    @write = create(:step, workflow: @body, name: "Write", position: 1)
    @approval = create(:step, workflow: @body, name: "Sign off", position: 2, kind: "approval", agent: nil, depends_on_step_ids: [ @write.id ])
    @parent = create(:workflow, scope: @project, name: "Parent")
    @node = with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        create(:step, workflow: @parent, name: "Each", position: 1, kind: "run_workflow", agent: nil,
                      kind_config: { "workflow_id" => @body.id, "for_each" => { "items" => { "context" => "input.list" } } })
      end
    end
    @run = create(:workflow_run, :running, workflow: @parent, project: @project, user: @owner)
    @node_run = create(:step_run, workflow_run: @run, step: @node, state: "running")
    @node_run.update_columns(loop_items: [])
    @items = []
  end

  # One item: a child run of the For each with a finished Write step, one output and an approval step run in `state`.
  def add_item(state: "waiting_input", decision: nil, key: nil, files: { "draft.md" => "Hello" })
    index = @items.size
    child = create(:workflow_run, :running, workflow: @body, project: @project, user: @owner, parent_step_run: @node_run, item_index: index)
    write_run = create(:step_run, workflow_run: child, step: @write, state: "completed")
    approval_run = create(:step_run, workflow_run: child, step: @approval, state: state)
    approval_run.update_columns(decision: decision) if decision
    files.each { |name, text| add_asset(child, write_run, name, text) }
    @items << { "index" => index, "key" => key || "item-#{index}", "value" => {}, "run_id" => child.id }
    @node_run.update_columns(loop_items: @items)
    [ child, approval_run, write_run ]
  end

  def add_asset(child, producer, name, text, content_type: nil, **attrs)
    content_type ||= { ".png" => "image/png", ".bin" => "application/octet-stream" }.fetch(File.extname(name), "text/markdown")
    child.workflow_run_assets.create!(name: name, produced_by_step_run: producer, content_type: content_type, file_size: text.bytesize,
                                      file: WorkflowRunAssetUploader.upload(StringIO.new(text), :store), **attrs)
  end

  def review(user = @admin, step_run: @node_run, **options)
    Workflows::ApprovalReview.of(step_run.reload, user: user, asset_url: ASSET_URL, **options)
  end

  test "an entry exists only for an approval that waits for a decision" do
    waiting, = add_item
    add_item(state: "completed")
    add_item(state: "failed")
    add_item(state: "pending")
    add_item(decision: "approve")

    entries = review

    assert_equal [ waiting.id ], entries.map { |entry| entry[:child_run_id] }
  end

  test "an entry names the item, its run and the approval" do
    child, approval_run, = add_item(key: "x" * 120)

    entry = review.first

    assert_equal 0, entry[:index]
    assert_equal ("x" * 120).truncate(Workflows::LoopSummary::KEY_MAX), entry[:key]
    assert_equal child.id, entry[:child_run_id]
    assert_equal Rails.application.routes.url_helpers.company_project_workflow_run_path(@project, child, company_slug: @company.slug),
                 entry[:child_run_path]
    assert_equal approval_run.id, entry[:approval_step_run_id]
    assert_equal "Sign off", entry[:step_name]
  end

  test "can_decide follows the approval's deciders" do
    reviewer = create(:user, company: @company)
    other = create(:user, company: @company)
    _child, approval_run, = add_item
    approval_run.update_columns(reviewer_user_ids: [ reviewer.id ])
    @project.add_collaborator(reviewer)
    @project.add_collaborator(other)

    as_reviewer = review(reviewer).first
    as_other = review(other).first
    as_admin = review(@admin).first

    assert as_reviewer[:can_decide]
    assert_nil as_reviewer[:refusal]
    assert_equal false, as_other[:can_decide] # rubocop:disable Minitest/RefuteFalse
    assert_equal Approvals::Deciders.refusal(approval_run.reload), as_other[:refusal]
    assert as_admin[:can_decide]
    assert_nil as_admin[:refusal]
  end

  test "can_decide without named reviewers follows who may control the run" do
    add_item
    stranger = create(:user, company: @company)
    @project.add_collaborator(stranger)

    assert review(@owner).first[:can_decide]
    assert_equal false, review(stranger).first[:can_decide] # rubocop:disable Minitest/RefuteFalse
  end

  test "the token follows the approval and the outputs it waits on" do
    child, approval_run, write_run = add_item
    first = Workflows::ApprovalReview.token(approval_run)

    assert_equal first, Workflows::ApprovalReview.token(approval_run.reload)
    assert_equal first, review.first[:token]

    travel 1.minute do
      approval_run.touch
      second = Workflows::ApprovalReview.token(approval_run.reload)
      assert_not_equal first, second

      add_asset(child, write_run, "draft.md", "Newer")
      third = Workflows::ApprovalReview.token(approval_run.reload)
      assert_not_equal second, third

      add_asset(child, write_run, "extra.md", "A new name")
      assert_not_equal third, Workflows::ApprovalReview.token(approval_run.reload)
    end
  end

  test "the token changes when an output is edited and ignores an output of another step" do
    child, approval_run, write_run = add_item
    before = Workflows::ApprovalReview.token(approval_run)

    other_step = create(:step, workflow: @body, name: "Other", position: 3)
    other_run = create(:step_run, workflow_run: child, step: other_step, state: "completed")
    add_asset(child, other_run, "elsewhere.md", "x")
    assert_equal before, Workflows::ApprovalReview.token(approval_run.reload)

    travel(1.minute) { child.workflow_run_assets.find_by!(produced_by_step_run: write_run).touch }
    assert_not_equal before, Workflows::ApprovalReview.token(approval_run.reload)
  end

  test "the token of an entry is the token of its approval" do
    _child, approval_run, = add_item
    assert_equal Workflows::ApprovalReview.token(approval_run), review.first[:token]
  end

  test "the preview shows the newest output of each name from the steps the approval waits on" do
    child, _approval_run, write_run = add_item(files: { "b.md" => "old b", "a.md" => "text a" })
    add_asset(child, write_run, "b.md", "new b")
    other = create(:step_run, workflow_run: child, step: create(:step, workflow: @body, name: "Other", position: 3), state: "completed")
    add_asset(child, other, "hidden.md", "not waited on")

    preview = review.first[:preview]

    assert_equal [ [ "a.md", "text", "text a" ], [ "b.md", "text", "new b" ] ],
                 preview.map { |output| output.values_at(:name, :kind, :excerpt) }
  end

  test "the preview is capped at five outputs and two thousand characters" do
    files = (1..7).to_h { |n| [ "f#{n}.md", "x" * 3000 ] }
    add_item(files: files)

    preview = review.first[:preview]

    assert_equal 5, preview.size
    assert_equal [ 2000 ], preview.map { |output| output[:excerpt].length }.uniq
  end

  test "an output that is too large, not text or not valid UTF-8 carries its name and kind and no excerpt" do
    big = "y" * (Workflows::ApprovalReview::MAX_TEXT_BYTES + 1)
    child, = add_item(files: { "big.md" => big, "pic.png" => "PNG", "data.bin" => "bin" })
    write_run = child.step_runs.find_by!(step_id: @write.id)
    add_asset(child, write_run, "bad.md", "caf\xE9".b)

    by_name = review.first[:preview].index_by { |output| output[:name] }

    assert_equal %w[bad.md big.md data.bin pic.png], by_name.keys.sort
    assert_equal "text", by_name["big.md"][:kind]
    assert_equal "text", by_name["bad.md"][:kind]
    assert_equal "file", by_name["data.bin"][:kind]
    assert_equal [ nil, nil, nil, nil ], %w[big.md bad.md data.bin pic.png].map { |name| by_name[name][:excerpt] }
  end

  test "an image output carries its link from the passed lambda" do
    child, = add_item(files: { "chart.png" => "PNG", "note.md" => "n" })
    chart = child.workflow_run_assets.find_by!(name: "chart.png")

    by_name = review.first[:preview].index_by { |output| output[:name] }

    assert_equal "image", by_name["chart.png"][:kind]
    assert_equal "/runs/#{child.id}/assets/#{chart.id}", by_name["chart.png"][:image_url]
    assert_nil by_name["note.md"][:image_url]
  end

  test "a step run of another run's child never appears" do
    add_item
    other_node_run = create(:step_run, workflow_run: @run, step: @node, state: "running")
    foreign = create(:workflow_run, :running, workflow: @body, project: @project, user: @owner, parent_step_run: other_node_run, item_index: 0)
    create(:step_run, workflow_run: foreign, step: @approval, state: "waiting_input")

    assert_not_includes review.map { |entry| entry[:child_run_id] }, foreign.id
    assert_equal 1, review.size
  end

  test "a run kept from another project is left out" do
    child, = add_item
    child.update_columns(project_id: create(:project, company: @company, owner: @owner).id)

    assert_empty review
  end

  test "an excerpt reads only a bounded prefix of a file and charges the budget for it" do
    add_item(files: { "long.md" => "x" * 150_000 })
    budget = { files: 20, bytes: 1.megabyte }

    excerpt = review(budget: budget).first[:preview].first[:excerpt]

    assert_equal 2000, excerpt.length
    assert_equal 19, budget[:files]
    assert_operator 1.megabyte - budget[:bytes], :<=, Workflows::ApprovalReview::EXCERPT_CHARS * 4
  end

  test "a file whose stored size is unknown is read only up to the prefix" do
    child, = add_item(files: { "long.md" => "x" * 150_000 })
    asset = child.workflow_run_assets.first
    asset.update_columns(file_data: asset.file_data.merge("metadata" => asset.file_data["metadata"].except("size")))
    budget = { files: 20, bytes: 1.megabyte }

    excerpt = review(budget: budget).first[:preview].first[:excerpt]

    assert_equal 2000, excerpt.length
    assert_operator 1.megabyte - budget[:bytes], :<=, Workflows::ApprovalReview::EXCERPT_CHARS * 4
  end

  test "a prefix that cuts a multibyte character still gives a valid excerpt" do
    add_item(files: { "euro.md" => "\u20AC" * 3000 })

    assert_equal "\u20AC" * 2000, review.first[:preview].first[:excerpt]
  end

  test "outputs past the file budget carry name and kind and no excerpt" do
    2.times { add_item(files: { "a.md" => "one", "b.md" => "two" }) }
    budget = { files: 3, bytes: 1.megabyte }

    previews = review(budget: budget).flat_map { |entry| entry[:preview] }

    assert_equal [ "one", "two", "one", nil ], previews.map { |output| output[:excerpt] }
    assert_equal [ "a.md", "b.md", "a.md", "b.md" ], previews.map { |output| output[:name] }
    assert_equal 0, budget[:files]
  end

  test "outputs past the byte budget carry name and kind and no excerpt" do
    add_item(files: { "a.md" => "x" * 100, "b.md" => "y" * 100 })
    budget = { files: 20, bytes: 150 }

    previews = review(budget: budget).first[:preview]

    assert_equal [ "x" * 100, nil ], previews.map { |output| output[:excerpt] }
    assert_equal %w[text text], previews.map { |output| output[:kind] }
  end

  test "an item whose run is no longer running is not listed" do
    running, = add_item
    failed, = add_item
    pending, = add_item
    failed.update_columns(state: "failed")
    pending.update_columns(state: "pending")

    assert_equal [ running.id ], review.map { |entry| entry[:child_run_id] }
  end

  test "there are at most one hundred entries" do
    101.times { add_item(files: {}) }

    assert_equal (0...100).to_a, review.map { |entry| entry[:index] }
  end

  test "an entry with no loop items yields nothing" do
    @node_run.update_columns(loop_items: nil)

    assert_empty review
  end

  test "twenty-five items cost the same queries as one" do
    add_item
    one = count_queries { review }
    24.times { add_item }

    many = count_queries { review }

    assert_equal 25, review.size
    assert_equal one, many
  end

  def count_queries(&)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:sql].match?(/\A(BEGIN|COMMIT|SAVEPOINT|RELEASE)/) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &)
    count
  end
end
