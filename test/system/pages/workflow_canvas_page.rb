# frozen_string_literal: true

class WorkflowCanvasPage < SitePrism::Page
  set_url "/company/{company_slug}/projects/{project_id}/workflows/{workflow_id}/builder?view=canvas"

  def open(scenario)
    emulate!
    load(company_slug: scenario.company.slug, project_id: scenario.project.id, workflow_id: scenario.workflow.id)
    wait_until_ready
    self
  end

  def emulate!(time_zone: nil)
    cdp = page.driver.browser.page
    cdp.command("Emulation.setEmulatedMedia", features: [ { name: "prefers-reduced-motion", value: "reduce" } ])
    cdp.command("Emulation.setTimezoneOverride", timezoneId: time_zone) if time_zone
  end

  def wait_until_ready
    page.assert_selector "[data-testid='rf__node-start']", visible: :visible, wait: 15
    palette.assert_text :all, "Blocks"
  end

  def palette = page.find("[data-block-palette]")

  def node(id) = page.find("[data-testid='rf__node-#{id}']")

  def group(label) = page.find(".react-flow__node[aria-label='#{label}, collapsed']")

  def groups(label) = page.all(".react-flow__node[aria-label='#{label}, collapsed']")

  def instance_of(label) = group(label)["data-id"].delete_prefix("group:")

  def handle(owner, side, port) = page.find("[data-testid='handle:#{owner}:#{side}:#{port}']")

  def start_handle(key) = handle("start", :out, "ctx:#{key}")

  def edge_selector(id) = "[data-testid='rf__edge-#{id}']"

  def pane_rect
    page.evaluate_script("document.querySelector('.react-flow__pane').getBoundingClientRect().toJSON()")
  end
end
