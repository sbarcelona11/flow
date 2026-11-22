# frozen_string_literal: true

module DbRefusalAssertions
  # A failed statement aborts the surrounding test transaction, so each refusal runs in its own savepoint.
  def assert_db_refuses(&)
    assert_raises(ActiveRecord::StatementInvalid) { ApplicationRecord.transaction(requires_new: true, &) }
  end
end

ActiveSupport::TestCase.include DbRefusalAssertions
