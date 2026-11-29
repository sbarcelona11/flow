# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::SettingsAllowedHostsTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    @project.update!(settings: { "insights" => { "export" => false } })
  end

  teardown { teardown_authz }

  test "a project writer saves the list" do
    sign_in_as(@collaborator)

    patch company_project_settings_path(@project),
          params: { project: { name: @project.name }, http_allowed_hosts: [ "API.example.com", " ", "api.example.com", "data.example.org " ] }

    assert_response :redirect
    assert_equal [ "api.example.com", "data.example.org" ], @project.reload.http_allowed_hosts
    assert_equal({ "export" => false }, @project.settings["insights"], "other settings are kept")
  end

  test "an empty list clears it" do
    @project.update!(settings: { "http_allowed_hosts" => [ "a.example.com" ] })
    sign_in_as(@owner)

    patch company_project_settings_path(@project), params: { project: { name: @project.name }, http_allowed_hosts: [ "" ] }

    assert_equal [], @project.reload.http_allowed_hosts
  end

  test "an empty list sent as JSON, as the settings page does, clears it" do
    @project.update!(settings: { "http_allowed_hosts" => [ "a.example.com" ] })
    sign_in_as(@owner)

    patch company_project_settings_path(@project), params: { project: { name: @project.name }, http_allowed_hosts: [] }, as: :json

    assert_equal [], @project.reload.http_allowed_hosts
  end

  test "a request that leaves the list out keeps it" do
    @project.update!(settings: { "http_allowed_hosts" => [ "a.example.com" ] })
    sign_in_as(@owner)

    patch company_project_settings_path(@project), params: { project: { name: "Renamed" } }

    assert_equal [ "a.example.com" ], @project.reload.http_allowed_hosts
  end

  test "a bad host is refused with the others and the name unchanged" do
    sign_in_as(@owner)
    name = @project.name

    patch company_project_settings_path(@project), params: { project: { name: "Renamed" }, http_allowed_hosts: [ "ok.example.com", "10.0.0.1" ] }

    assert_response :redirect
    assert_equal [ [], name ], [ @project.reload.http_allowed_hosts, @project.name ]
  end

  test "a value that is not a list is refused" do
    sign_in_as(@owner)

    patch company_project_settings_path(@project), params: { project: { name: @project.name }, http_allowed_hosts: "a.example.com" }

    assert_equal [], @project.reload.http_allowed_hosts
  end

  test "a viewer can't" do
    sign_in_as(@viewer)

    patch company_project_settings_path(@project), params: { project: { name: @project.name }, http_allowed_hosts: [ "evil.example" ] }

    assert_equal [], @project.reload.http_allowed_hosts
  end

  test "the settings page carries the list" do
    @project.update!(settings: { "http_allowed_hosts" => [ "a.example.com" ] })
    sign_in_as(@owner)

    get company_project_settings_path(@project)

    assert_inertia_props { |props| props[:project][:httpAllowedHosts] == [ "a.example.com" ] }
  end

  test "the settings page says who may edit the list" do
    sign_in_as(@viewer)
    get company_project_settings_path(@project)
    assert_inertia_props { |props| props[:project][:canEditHosts] == false }

    sign_in_as(@collaborator)
    get company_project_settings_path(@project)
    assert_inertia_props { |props| props[:project][:canEditHosts] == true }
  end
end
