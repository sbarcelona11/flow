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
      text.to_enum(:scan, CALL).map { Regexp.last_match.begin(0) }.reject { |at| text[at, 400].match?(/\buser:\s*\S/) }.map { path }
    end
    assert_empty offenders.uniq
  end
end
