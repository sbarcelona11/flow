# frozen_string_literal: true

class WorkflowCanvasPage < SitePrism::Page
  DROP_SCRIPT = <<~JS
    const [source, target, x, y] = arguments;
    const dataTransfer = new DataTransfer();
    const fire = (el, type, at = {}) =>
      el.dispatchEvent(new DragEvent(type, { bubbles: true, cancelable: true, dataTransfer, ...at }));
    fire(source, 'dragstart');
    const at = { clientX: x, clientY: y };
    fire(target, 'dragenter', at); fire(target, 'dragover', at); fire(target, 'drop', at);
    fire(source, 'dragend');
  JS

  set_url "/company/{company_slug}/projects/{project_id}/workflows/{workflow_id}/builder?view=canvas"

  def open(scenario, ready_group: nil, hold_aixle_blocks: nil)
    @ready_group = ready_group
    hold_aixle(hold_aixle_blocks) if hold_aixle_blocks
    emulate!
    load(company_slug: scenario.company.slug, project_id: scenario.project.id, workflow_id: scenario.workflow.id)
    wait_until_ready
    self
  end

  # The run page's Canvas tab: the run's workflow, read-only, with the run on its steps.
  def open_run(scenario, run)
    emulate!
    page.visit "/company/#{scenario.company.slug}/projects/#{scenario.project.id}/workflow_runs/#{run.id}"
    page.find("[role='tab']", text: "Canvas").click
    page.assert_selector "[role='region'][aria-label='Workflow canvas'] .react-flow__node", visible: :visible, wait: 15
    # React Flow resolves its initial fit on the first batch of node measurements, so now and then it frames one node at
    # maxZoom. Fitting again is what a person does, and leaves every node in view to click.
    fit_view
    self
  end

  # Whether an element lies wholly inside the window, as drawn now, without scrolling to it.
  def in_window?(element)
    page.evaluate_script(<<~JS, element)
      (function (el) {
        const r = el.getBoundingClientRect();
        return r.top >= 0 && r.left >= 0 && r.bottom <= window.innerHeight && r.right <= window.innerWidth;
      })(arguments[0])
    JS
  end

  def run_state(step) = node(step.id).find("[role='group'][aria-label='Run state of #{step.name}']")

  def outputs_button(step) = node(step.id).find_button("Open outputs of #{step.name}")

  def run_picker = page.find("button", text: /\A(Showing run #\d+|No run shown|Run not found) ▾\z/)

  def emulate!(time_zone: nil, color_scheme: nil)
    cdp = page.driver.browser.page
    features = [ { name: "prefers-reduced-motion", value: "reduce" } ]
    features << { name: "prefers-color-scheme", value: color_scheme } if color_scheme
    cdp.command("Emulation.setEmulatedMedia", features: features)
    cdp.command("Emulation.setTimezoneOverride", timezoneId: time_zone) if time_zone
  end

  def wait_until_ready
    page.assert_selector "[data-testid='rf__node-start']", visible: :visible, wait: 15
    palette.assert_text :all, "Blocks"
    page.assert_selector ".react-flow__node[aria-label^='Group #{@ready_group},']", wait: 15 if @ready_group
  end

  def hold_aixle(seconds)
    @held = []
    page.driver.browser.network.intercept
    page.driver.browser.page.on(:request) do |request|
      if request.url.include?("/blocks/aixle")
        @held << Thread.new do
          sleep seconds
          request.continue
        rescue Ferrum::Error
          nil
        end
      else
        request.continue
      end
    end
  end

  def release_held = Array(@held).each(&:join)

  def palette = page.find("[data-block-palette]")

  def node_selector(id) = "[data-testid='rf__node-#{id}']"

  def node(id) = page.find(node_selector(id))

  def group(label) = page.find(group_selector(label))

  def group_selector(label) = ".react-flow__node[aria-label^='Group #{label},'][aria-label$=', collapsed']"

  def instance_of(label) = group(label)["data-id"].delete_prefix("group:")

  def add_node(label) = palette.click_button(label, exact_text: true)

  # A step's node, found by the name it shows (its aria-label also names the steps it runs after).
  def step_node(name)
    page.find(:xpath, "//*[contains(@class,'react-flow__node-step')][./div/div[normalize-space(.)='#{name}']]")
  end

  def step_id(name) = step_node(name)["data-id"]

  # Drags from a condition's `then` or `else` handle to a step's in handle.
  def connect_branch(from:, branch:, to:)
    source = page.find("[data-testid='handle:#{step_id(from)}:branch:#{branch}']")
    target = page.find("[data-testid='handle:#{step_id(to)}:in']")
    drag_pointer(source, target)
  end

  # The text drawn on the branch edge between two steps.
  def edge_label(from:, to:) = page.find("[data-testid='edge-label:dep:#{step_id(from)}->#{step_id(to)}']").text

  def handle(owner, side, port) = page.find("[data-testid='handle:#{owner}:#{side}:#{port}']")

  def start_handle(key) = handle("start", :out, "ctx:#{key}")

  def edge_selector(id) = "[data-testid='rf__edge-#{id}']"

  def press(element, key)
    page.execute_script("arguments[0].focus()", element)
    page.driver.browser.keyboard.type(key)
  end

  EDGE_POINT_SCRIPT = <<~JS
    (function (selector) {
    const path = document.querySelector(selector + ' path.react-flow__edge-interaction') || document.querySelector(selector + ' path');
    const edge = path.closest('.react-flow__edge');
    const total = path.getTotalLength();
    const ctm = path.getScreenCTM();
    for (let i = 1; i < 40; i++) {
      const p = path.getPointAtLength((total * i) / 40);
      const x = ctm.a * p.x + ctm.c * p.y + ctm.e;
      const y = ctm.b * p.x + ctm.d * p.y + ctm.f;
      const hit = document.elementFromPoint(x, y);
      if (hit && edge.contains(hit)) return [x, y];
    }
    return null;
    })
  JS

  def edge_point(id) = page.evaluate_script("#{EDGE_POINT_SCRIPT}(#{edge_selector(id).to_json})")

  def remove_edge(id)
    select_edge(id)
    page.driver.browser.keyboard.type(:Delete)
  end

  def select_edge(id)
    x, y = edge_point(id)
    raise "no point of #{id} can be clicked" unless x

    mouse = page.driver.browser.mouse
    mouse.move(x: x, y: y)
    mouse.down
    mouse.up
    page.assert_selector "#{edge_selector(id)}.selected"
  end

  def edge_stroke_width(id)
    page.evaluate_script("parseFloat(getComputedStyle(document.querySelector(#{"#{edge_selector(id)} path.react-flow__edge-path".to_json})).strokeWidth)")
  end

  EDGE_COLOUR_SCRIPT = <<~JS
    (function (selector, token) {
      const probe = document.createElement('span');
      probe.style.color = `var(${token})`;
      document.body.appendChild(probe);
      const resolved = getComputedStyle(probe).color;
      probe.remove();
      return [getComputedStyle(document.querySelector(selector + ' path.react-flow__edge-path')).stroke, resolved];
    })
  JS

  # The colour an edge's path is stroked in, and the colour the token resolves to.
  def edge_colour(id, token)
    page.evaluate_script("#{EDGE_COLOUR_SCRIPT}(#{edge_selector(id).to_json}, #{token.to_json})")
  end

  def pane_rect
    page.evaluate_script("document.querySelector('.react-flow__pane').getBoundingClientRect().toJSON()")
  end

  # Chrome's CDP mouse input never starts an HTML5 drag, and pressing the mouse on the entry's
  # button is a click that inserts the block a second time (Review Focus 1). The events are
  # dispatched by script with one shared DataTransfer and no mouse event, so this proves the
  # app's dragstart/dragover/drop handlers, payload, drop position and insertion, not that the
  # browser starts a native drag (see the manual checklist).
  def drop_block(label, offset:)
    palette.fill_in "Search blocks", with: label
    source = palette.find("li[draggable]", text: label, match: :first)
    pane = page.find(".react-flow__pane")
    rect = pane_rect
    page.execute_script(DROP_SCRIPT, source, pane, rect["x"] + offset[0], rect["y"] + offset[1])
  end

  def drag_pointer(from, to, steps: 12)
    x1, y1 = from.native.node.pinpoint
    x2, y2 = to.is_a?(Array) ? to : to.native.node.pinpoint
    mouse = page.driver.browser.mouse
    mouse.move(x: x1, y: y1)
    mouse.down
    mouse.move(x: x2, y: y2, steps: steps)
    mouse.up
  end

  def move_node(node, dx:, dy:)
    rect = node.rect
    x1 = rect["x"] + 24
    y1 = rect["y"] + 12
    mouse = page.driver.browser.mouse
    mouse.move(x: x1, y: y1)
    mouse.down
    mouse.move(x: x1 + dx, y: y1 + dy, steps: 12)
    mouse.up
  end

  def pane_point
    rect = pane_rect
    point = [ rect["x"] + rect["width"] - 40, rect["y"] + rect["height"] - 40 ]
    raise "no empty canvas at #{point}" unless on_pane?(*point)

    point
  end

  def on_pane?(x, y)
    page.evaluate_script("document.elementFromPoint(#{x}, #{y}).classList.contains('react-flow__pane')")
  end

  # Drops a wire from a port handle on the empty canvas, `offset` pixels from the pane's top left corner.
  def drop_wire_on_pane(handle, offset:)
    rect = pane_rect
    point = [ rect["x"] + offset[0], rect["y"] + offset[1] ]
    raise "no empty canvas at #{point}" unless on_pane?(*point)

    drag_pointer(handle, point)
    search_panel
  end

  # Picks an offer of the typed search once the server has said which nodes fit.
  def pick_typed(label)
    panel = search_panel
    panel.assert_selector "[role='status']", text: /\A\d+ nodes? fits?\z/, wait: 15
    panel.find("[role='option'] [id$='-name']", exact_text: label).click
    page.assert_no_selector "input[role='combobox'][aria-label='Search nodes']"
  end

  PORT_COLOUR_SCRIPT = <<~JS
    (function (handle, token) {
      const probe = document.createElement('span');
      probe.style.color = `var(${token})`;
      document.body.appendChild(probe);
      const resolved = getComputedStyle(probe).color;
      probe.remove();
      const shape = getComputedStyle(handle, '::after');
      const drawn = parseFloat(shape.width) > 0 && parseFloat(shape.height) > 0 ? shape.backgroundColor : 'not drawn';
      return [drawn, resolved];
    })
  JS

  # The colour a port handle's shape (its ::after) is drawn in, or "not drawn" when it has no area,
  # and the colour the token resolves to.
  def port_colour(handle, token)
    page.evaluate_script("#{PORT_COLOUR_SCRIPT}(arguments[0], #{token.to_json})", handle)
  end

  # Three times the device scale, so a port's shape and colour can be told apart at the fitted zoom.
  def screenshot_canvas(path)
    page.driver.browser.screenshot(path: path.to_s, selector: ".react-flow", scale: 3)
  end

  def open_search_by_double_click(point = pane_point)
    x, y = point
    mouse = page.driver.browser.mouse
    mouse.move(x: x, y: y)
    [ 1, 2 ].each do |count|
      mouse.down(count: count)
      mouse.up(count: count)
    end
    search_panel
    point
  end

  def search_panel
    page.find(:xpath, "//input[@role='combobox'][@aria-label='Search nodes']/ancestor::div[contains(@class,'mantine-Paper-root')][1]")
  end

  def search_and_pick(text, origin: nil)
    panel = search_panel
    panel.find("label", text: origin, exact_text: true).click if origin
    panel.find("input[role='combobox']").send_keys(text)
    panel.assert_selector "[role='option'][aria-selected='true']", text: /#{Regexp.escape(text)}/i
    panel.find("input[role='combobox']").send_keys(:enter)
    page.assert_no_selector "input[role='combobox'][aria-label='Search nodes']"
  end

  def zoom
    page.evaluate_script("new DOMMatrixReadOnly(getComputedStyle(document.querySelector('.react-flow__viewport')).transform).a")
  end

  def fit_view = page.find(".react-flow__controls-fitview").click

  # The pointer ends on the empty canvas: left on a node, its hover would keep that node's fields showing.
  def zoom_in_at(element, level)
    x, y = element.native.node.pinpoint
    mouse = page.driver.browser.mouse
    mouse.move(x: x, y: y)
    30.times do
      break if zoom >= level

      mouse.wheel(delta_y: -50)
    end
    raise "the canvas stayed at zoom #{zoom}, below #{level}" unless zoom >= level

    rest_x, rest_y = pane_point
    mouse.move(x: rest_x, y: rest_y)
  end

  def zoom_out_below(level)
    20.times do
      break if zoom < level

      page.find(".react-flow__controls-zoomout").click
    end
    raise "the canvas stayed at zoom #{zoom}, not below #{level}" unless zoom < level
  end

  def pick(label, option, absent: [])
    page.find_field(label).click
    page.assert_selector "[role='option']", text: option, exact_text: true
    absent.each { |name| page.assert_no_selector "[role='option']", text: name }
    page.find("[role='option']", text: option, exact_text: true).click
  end

  def save!(live: true)
    page.click_button "Save", exact: true
    page.click_button "Save to live", exact: true if live
    page.assert_selector "button[disabled]:not([data-loading])", text: /\ASave\z/, wait: 15
  end
end
