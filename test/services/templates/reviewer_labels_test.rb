# frozen_string_literal: true

require "test_helper"

class Templates::ReviewerLabelsTest < ActiveSupport::TestCase
  test "string and integer keys become integer step ids, labels are stripped" do
    assert_equal({ 12 => "Account manager", 7 => "Lead" }, Templates::ReviewerLabels.clean("12" => "  Account manager ", 7 => "Lead"))
  end

  test "keys that are not a step id and labels that are not text are dropped" do
    cleaned = Templates::ReviewerLabels.clean("abc" => "x", "1.5" => "x", "" => "x", "3" => 5, "4" => nil, "5" => "   ", "6" => [ "a" ])

    assert_equal({}, cleaned)
  end

  test "a label is cut to 80 characters" do
    assert_equal 80, Templates::ReviewerLabels.clean("1" => "a" * 200)[1].size
  end

  test "control and invisible formatting characters are removed" do
    cleaned = Templates::ReviewerLabels.clean("1" => "Account\n\tmanager‮​\u0000!")

    assert_equal "Account manager!", cleaned[1]
  end

  test "runs of spaces inside the label collapse to one" do
    assert_equal "Account manager", Templates::ReviewerLabels.clean("1" => "Account     manager")[1]
  end

  test "anything that is not a hash gives no labels" do
    assert_equal({}, Templates::ReviewerLabels.clean("nope"))
    assert_equal({}, Templates::ReviewerLabels.clean(nil))
  end

  test "request parameters are read as the hash they hold" do
    params = ActionController::Parameters.new(reviewer_labels: { "9" => "Owner" })

    assert_equal({ 9 => "Owner" }, Templates::ReviewerLabels.clean(params[:reviewer_labels]))
  end
end
