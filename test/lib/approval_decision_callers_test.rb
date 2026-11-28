# frozen_string_literal: true

require "test_helper"

# A decision on an approval is checked against the person acting
# (Approvals::Deciders). A caller that omits user: could not be checked, so
# every call site must name who is acting.
class ApprovalDecisionCallersTest < ActiveSupport::TestCase
  CALL = /WorkflowService\.(?:resolve_approval|skip_step|edit_approval_output)\(/

  test "every decision call names the person acting" do
    offenders = Dir[Rails.root.join("{app,lib}/**/*.rb")].flat_map do |path|
      text = File.read(path)
      text.to_enum(:scan, CALL).map { Regexp.last_match.end(0) }.reject { |from| arguments_at(text, from).match?(/\buser:\s*\S/) }.map { path }
    end
    assert_empty offenders.uniq
  end

  test "the check reads only the call's own arguments" do
    text = "WorkflowService.skip_step(step_run: a)\nWorkflowService.skip_step(step_run: b, user: u)"
    assert_not arguments_at(text, text.index("(") + 1).match?(/\buser:/)
  end

  private

  def arguments_at(text, from)
    depth = 1
    index = from
    while depth.positive? && index < text.length
      depth += 1 if text[index] == "("
      depth -= 1 if text[index] == ")"
      index += 1
    end
    text[from...index]
  end
end
