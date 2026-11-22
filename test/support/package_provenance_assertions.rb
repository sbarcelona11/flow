# frozen_string_literal: true

# Shared by the three models that carry PackageProvenance. `provenance_record` builds a saved, reviewed, enabled row.
module PackageProvenanceAssertions
  extend ActiveSupport::Concern

  included do
    test "a package-origin row is valid and is held disabled until reviewed" do
      record = provenance_record(origin: "package", reviewed_at: nil, enabled: true)

      assert_not record.enabled?
      assert_equal "package", record.origin
    end

    test "an enabled row can't carry a package revocation, in the model or in the DB" do
      record = provenance_record

      record.package_revoked_at = Time.current
      assert_not record.valid?
      assert_includes record.errors[:enabled], "can't be enabled after the package was revoked"

      assert_db_refuses { record.class.where(id: record.id).update_all(package_revoked_at: Time.current) }
      assert_db_refuses { record.reload.update_columns(package_revoked_at: Time.current) }
    end

    test "a disabled row can carry a package revocation" do
      record = provenance_record
      record.update_columns(enabled: false)
      record.package_revoked_at = Time.current

      assert_predicate record, :valid?
      assert_predicate record, :package_revoked?
    end

    test "the DB refuses an origin outside the known set" do
      record = provenance_record
      assert_db_refuses { record.update_columns(origin: "registry") }
      assert_nothing_raised { record.update_columns(origin: "package") }
    end

    test "a row remembers the install that created it and keeps living when the install goes" do
      install = TemplateInstall.create!(project: record_project, namespace: "acme", slug: "x", version: 1, commit_sha: "abc",
                                        package_digest: "d" * 64, idempotency_key: SecureRandom.hex(4))
      record = provenance_record(template_install: install)

      assert_equal install, record.reload.template_install
      install.destroy!
      assert_nil record.reload.template_install_id
    end
  end
end
