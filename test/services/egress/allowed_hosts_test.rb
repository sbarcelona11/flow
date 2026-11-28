# frozen_string_literal: true

require "test_helper"

class Egress::AllowedHostsTest < ActiveSupport::TestCase
  setup { @project = create(:project, :standalone) }

  test "hosts are validated" do
    assert_empty Egress::AllowedHosts.errors([ "api.example.com", "Data.Example.org" ])
    [ "https://a.com", "10.0.0.1", "*.a.com", "a.com/path", "a b.com", "a.com:8080", "", "2852039166", "[::1]", "a..com", "-a.com", "a" * 254 ].each do |bad|
      assert_equal [ "#{bad} is not a host name" ], Egress::AllowedHosts.errors([ bad ]), bad.inspect
    end
    assert_equal [ "#{Egress::AllowedHosts::MAX + 1} hosts is more than the limit of #{Egress::AllowedHosts::MAX}" ],
                 Egress::AllowedHosts.errors((0..Egress::AllowedHosts::MAX).map { |i| "h#{i}.example.com" })
    assert_equal [ "1 is not a host name" ], Egress::AllowedHosts.errors([ 1 ])
  end

  test "the list is read lowercased and a missing or malformed one is empty" do
    assert_equal [], Egress::AllowedHosts.for(@project)
    @project.update!(settings: { "http_allowed_hosts" => [ "API.example.com" ] })
    assert_equal [ "api.example.com" ], Egress::AllowedHosts.for(@project)
    assert_equal [ "api.example.com" ], @project.http_allowed_hosts
    @project.update_column(:settings, { "http_allowed_hosts" => "api.example.com" })
    assert_equal [], Egress::AllowedHosts.for(@project)
  end

  test "a host matches exactly, ignoring case and a trailing dot" do
    @project.update!(settings: { "http_allowed_hosts" => [ "api.example.com" ] })

    assert Egress::AllowedHosts.allowed?(@project, "API.Example.com.")
    assert_not Egress::AllowedHosts.allowed?(@project, "evil.api.example.com")
    assert_not Egress::AllowedHosts.allowed?(@project, "example.com")
    assert_not Egress::AllowedHosts.allowed?(@project, nil)
  end

  test "the project refuses a bad list" do
    @project.settings = { "http_allowed_hosts" => [ "10.0.0.1" ] }

    assert_not @project.valid?
    assert_equal [ "10.0.0.1 is not a host name" ], @project.errors[:http_allowed_hosts]
  end
end
