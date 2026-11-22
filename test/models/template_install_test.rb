# frozen_string_literal: true

require "test_helper"

class TemplateInstallTest < ActiveSupport::TestCase
  setup { @project = create(:project, :standalone) }

  def install(**attrs)
    TemplateInstall.create!({ project: @project, namespace: "acme", slug: "x", version: 1, commit_sha: "abc",
                              package_digest: "d" * 64, idempotency_key: SecureRandom.hex(4) }.merge(attrs))
  end

  test "an install can point at its package version, its dependent parent and the install it upgraded" do
    version = create(:package_version)
    parent = install
    previous = install
    child = install(package_version: version, required_by: parent, upgraded_from: previous)

    assert_equal [ version, parent, previous ], [ child.package_version, child.required_by, child.upgraded_from ]
    assert_nil child.uninstalled_at
  end

  test "deleting the parent or the earlier install leaves the install, and a version in use can't be deleted" do
    version = create(:package_version)
    parent = install
    child = install(package_version: version, required_by: parent, upgraded_from: parent)

    parent.destroy!
    assert_equal [ nil, nil ], [ child.reload.required_by_id, child.upgraded_from_id ]

    assert_db_refuses { PackageVersion.where(id: version.id).delete_all }
  end

  test "uninstalled_by is cleared when the user goes" do
    user = create(:user)
    gone = install(uninstalled_at: Time.current, uninstalled_by: user)

    user.destroy!

    assert_nil gone.reload.uninstalled_by_id
    assert_not_nil gone.uninstalled_at
  end
end
