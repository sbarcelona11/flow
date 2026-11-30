# frozen_string_literal: true

require "test_helper"

module Catalog
  class LocalFirstWaveTest < ActiveSupport::TestCase
    NAMESPACE = "aixle-connectors"
    PACKAGES = Rails.root.join("catalog/templates", NAMESPACE)
    FIXTURE = Rails.root.join("test/fixtures/files/templates/dev-team-sdlc")

    def slugs = PACKAGES.children.select(&:directory?).map { |dir| dir.basename.to_s }.sort

    def pilot_slugs = Rails.root.join("catalog/templates/aixle-pilots").children.select(&:directory?).map { |dir| dir.basename.to_s }.sort

    test "refuses to run outside development and test, before writing anything" do
      error = assert_raises(LocalFirstWave::Refused) { LocalFirstWave.load!(env: ActiveSupport::EnvironmentInquirer.new("production")) }

      assert_match(/development and test/, error.message)
      assert_equal 0, CatalogTemplate.count
    end

    test "lists every first-wave package in the public catalog through the catalog sync, approved and installable" do
      result = LocalFirstWave.load!

      assert_equal [ slugs.size + pilot_slugs.size, [] ], [ result.upserted, result.skipped ]
      assert_equal slugs, CatalogTemplate.listed.where(namespace: NAMESPACE).order(:slug).pluck(:slug)
      slugs.each do |slug|
        row = CatalogTemplate.find_by!(namespace: NAMESPACE, slug: slug)
        assert_equal Templates::Package.from_directory(PACKAGES.join(slug)).digest, row.package_digest
        assert row.current_version&.installable_now?, slug
      end
      assert_equal [ "Aixle connectors", [ "AixleHQ" ] ], CatalogNamespace.find_by!(name: NAMESPACE).then { |row| [ row.display_name, row.owners ] }
    end

    test "both local namespaces are listed with their publishers" do
      result = LocalFirstWave.load!

      assert_equal [], result.skipped
      assert_equal %w[aixle-connectors aixle-pilots], LocalFirstWave::NAMESPACES
      assert_equal [ "monthly-report" ], pilot_slugs
      assert_equal pilot_slugs, CatalogTemplate.listed.where(namespace: "aixle-pilots").order(:slug).pluck(:slug)
      assert_equal slugs.size, CatalogTemplate.listed.where(namespace: NAMESPACE).count
      assert_equal [ [ "Aixle connectors", [ "AixleHQ" ], true ], [ "Aixle pilots", [ "AixleHQ" ], true ] ],
                   CatalogNamespace.where(name: LocalFirstWave::NAMESPACES).order(:name).map { |row| [ row.display_name, row.owners, row.verified ] }
    end

    test "loading again changes nothing" do
      LocalFirstWave.load!

      assert_no_difference -> { PackageVersion.count } do
        assert LocalFirstWave.load!.unchanged
      end
    end

    test "keeps what the catalog already mirrored listed, with its publisher" do
      Templates::CatalogSync.new(client: FakeTemplatesRepository.new.add_template_dir(FIXTURE)).call
      mirrored = CatalogTemplate.find_by!(namespace: "acme", slug: "dev-team-sdlc")

      LocalFirstWave.load!

      assert_equal [ nil, mirrored.package_digest ], mirrored.reload.then { |row| [ row.revoked_at, row.package_digest ] }
      assert PackageVersion.public_catalog.find_by!(namespace: "acme", slug: "dev-team-sdlc").installable_now?
      assert_equal [ "Acme Corp", [ "acme-bot" ] ], CatalogNamespace.find_by!(name: "acme").then { |row| [ row.display_name, row.owners ] }
    end

    test "a package the validator refuses is skipped, not listed" do
      root = Pathname(Dir.mktmpdir)
      FileUtils.mkdir_p(root.join("templates"))
      FileUtils.cp_r(PACKAGES, root.join("templates", NAMESPACE))
      broken = root.join("templates", NAMESPACE, slugs.first, "template.yaml")
      broken.write(broken.read.sub('base_url: "https://', 'base_url: "http://'))

      result = LocalFirstWave.load!(root: root)

      assert_equal [ "#{NAMESPACE}/#{slugs.first}" ], result.skipped.pluck(:identifier)
      assert_nil CatalogTemplate.find_by(namespace: NAMESPACE, slug: slugs.first)
    ensure
      FileUtils.rm_rf(root)
    end
  end
end
