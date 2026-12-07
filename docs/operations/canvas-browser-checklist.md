# Workflow canvas: manual browser checklist

Four system tests drive the workflow canvas in headless Chromium (Capybara + Cuprite). This checklist is what they cannot
prove: native drag and drop, how the canvas looks, what a screen reader says, touch, other browsers, zoom, and the
native date and time widget. Run it with the action flags on, in a staging project, before a release that touches
`app/frontend/pages/Projects/Workflows/canvas/` or the builder's side panels. It takes about 20 minutes.
How the tests work and how to run them: [Browser tests of the builder](../architecture/workflows.md#browser-tests-of-the-builder).

## What the four journeys already prove

Do not repeat these by hand.

- **Blocks** (`test/system/workflow_canvas_blocks_test.rb`): the canvas opens with no browser error; two blocks dropped
  from the library (scripted drop, exactly one group each) land at the drop point; a port is connected to a port with the
  mouse; a release on empty canvas makes no edge; a node is moved; Save and reload keep the binding, the position and the edge.
  A seeded run then shows on the run page's Canvas tab: each state as a word, a failed step's error, an image thumbnail and
  a text's first line; the text opens in the asset viewer through the download path; a state change arrives live; the
  builder's run picker shows the same run and states.
- **Wiring** (`workflow_canvas_wiring_test.rb`): the 8 px frame-edge handles of an expanded group and all eleven Start
  handles are reachable by the pointer; a type mismatch shows the server's reason and leaves no edge, binding or
  dependency, also after Save; binding by keyboard (**Bind to…**) and from Start is stored; an edge and a node are removed;
  the legacy group shows "Inputs fixed when inserted"; Start is inside the pane at the default window size.
- **Data panels** (`workflow_data_panels_test.rb`): Transform data, Read a URL (secret, header, prefix) and Approval
  reviewers are filled, Saved and read back; the node subtitles; the result format, the timeout and a block's typed input
  edited on the canvas, Saved and read back, and gone below zoom 0.6; the allowed host.
- **Run form** (`workflow_run_form_test.rb`): a number typed key by key keeps its decimal; a date and time typed in
  Europe/Madrid reaches the server with `+01:00`; the run starts and its page loads.

Each item below ends with a line to fill in: `Checked: <date>, <browser and version>, <person>`.

## 1. Native drag from the block library

The journeys dispatch the drop events by script, because CDP mouse input does not start an HTML5 drag. The app's drop
handler, payload, position and insertion are proven; the browser's own drag is not.

Do this in Chrome, Firefox and Safari. Open a workflow canvas with the Blocks palette open.

- [ ] Press on a block entry and drag it onto an empty part of the canvas, then release.
  Expect: a drag image follows the pointer, the pane shows a drop outline while the pointer is over it, exactly one
  new group appears under the pointer, the outline is gone, and no Connect-inputs dialog opens twice.
- [ ] Drag a second entry and release it back over the palette itself, on the entry you started from.
  Expect: no block is inserted by the click that ends the drag (a click is suppressed after a drag).
- [ ] Click an entry without dragging.
  Expect: the block is inserted once, as before (the click still works).
- [ ] Start a drag, move over the pane, then press Esc (or drop outside the window).
  Expect: the drop outline on the pane clears and nothing is inserted. This is the cancelled-drag case where no
  `dragleave` arrives.
- [ ] Firefox only: confirm a drag really starts from an entry. Firefox does not start a drag from a `<button>`; if the
  entry does not drag, the library has no mouse route to drop in Firefox and the click is the only way. Record which.

Checked: ______

## 2. Layout, colours, truncation, dark mode

- [ ] At 1400 x 900, then 1280 x 800, then 1024 x 700: the whole canvas is readable, no node text overlaps another
  node, long block names and subtitles end in an ellipsis instead of breaking the node.
- [ ] Start node with a schedule trigger (ten outputs, plus any run-form inputs): every output row is readable and
  its handle sits on the node's right edge.
- [ ] Zoom the canvas out with the mouse wheel to about 40 % and in to 150 %: handles stay on the node edges, edges
  follow them.
- [ ] Switch the app to dark mode and repeat the first item: text, edges, handles, the drop outline and the problem
  badges keep readable contrast. Switch back to light.
- [ ] A Read a URL node with a long URL and a Transform data node with a long expression: the subtitle is clipped
  to one line (60 characters) and does not widen the node.

Checked: ______

## 3. The floating palette over Start

The Blocks palette floats over the left of the pane and the first fit ignores it. At the default test window Start
clears the palette by about 18 px; a shorter window or one more palette entry can put Start under it.

- [ ] Open a workflow that has a schedule trigger, with the palette open, at window heights 1400, 1000, 800 and 700
  px (resize, then press **Fit view** (the zoom controls' button)).
  Expect: Start's handles are not under the palette. Write down the smallest height where they still are not.
  Under it is the known open limit "Start sits beside the floating palette" in
  [the known limits](../architecture/workflows.md#browser-tests-of-the-builder); it is not a new regression unless Start is
  clearly worse than the 18 px that limit describes.
- [ ] Collapse the palette and press **Fit view** (the zoom controls' button): Start moves into the freed space or stays put, and is fully visible.

Checked: ______

## 4. The connect dialog and the legacy chip

- [ ] Drop a block that has inputs at 1280 x 800: the Connect-inputs dialog fits, every row and its menu is readable,
  and the buttons are reachable without scrolling the page.
- [ ] The journeys only press **Insert without connecting**. Here, in the same dialog, pick an earlier block's output
  for one input, a Start value for another, and type a literal for a third, then press **Insert**.
  Expect: the group is inserted with an edge for each picked source, none for the literal, and **Save** keeps them.
- [ ] Narrow the window to about 390 px wide (or use the browser's device mode) and open the dialog again.
  Expect: it fits the width, no horizontal page scroll, the primary button is reachable.
- [ ] Focus a legacy group's chip with the Tab key (do not use the mouse).
  Expect: its tooltip "Inputs fixed when inserted" appears on keyboard focus and goes on blur.

Checked: ______

## 5. Handles at browser zoom

The journeys run at 100 %, one device pixel per CSS pixel.

- [ ] Set browser zoom to 150 %, expand a group and drag from a frame-edge handle (8 px wide) to another block's input.
  Expect: the connection is made. Repeat at 100 % and on a hi-DPI display if you have one.
- [ ] At 150 % drag from a Start output to a block input: made, and Start's rows are all reachable.

Checked: ______

## 6. Keyboard and screen reader

Use VoiceOver (Safari, macOS) or NVDA (Firefox or Chrome, Windows). The journeys assert only the text the announcer
element receives, not what a reader says.

- [ ] Tab to an input row on a block node and press Enter on **Bind to…**. Expect the screen reader says what the
  button binds ("Bind ... to ..."), the menu items read as menu items, and Enter on one binds it.
  The announcer says a connection was made.
- [ ] Tab to **Run after…** on a step and make a dependency; the announcer reports it.
- [ ] Remove a binding edge without the mouse. An edge's centre can be covered by another element, so the journey
  clicks a point of the edge that is free and then presses Delete; a person who only uses the keyboard has to focus the
  edge, then press Delete or Backspace. Confirm you can reach
  the edge with Tab, that the screen reader names it ("Start feeds ..." or the equivalent), and that Delete removes it
  and the announcer says so. If the edge cannot be focused at all, note it: this is an accessibility observation, not
  a failure of the journeys.
- [ ] Turn on the system setting "reduce motion": the canvas fits and zooms without animation.
- [ ] Open a run that is still going in the builder's run picker (or the run page's Canvas tab). Expect the screen reader
  says each step's new state once ("... Running", then "... Completed"), and says nothing for states already there when
  the run first showed. With reduce motion on, a running step does not pulse; it shows a still icon.

Checked: ______

## 7. Touch

- [ ] On a touch screen (tablet or phone): the canvas pans with one finger on the pane and zooms by pinching.
- [ ] Dragging from a handle makes a connection, or the menu route (**Bind to…**) works instead. Record which.
- [ ] The library entries insert a block on tap.

Checked: ______

## 8. Browsers other than Chromium

- [ ] In Firefox and Safari run the connect and Save path: drop one block with the click, connect two ports, press
  **Save**, reload. Expect: the group, the edge and the position are still there and the console shows no error.
- [ ] Open the browser console in each browser during this checklist. Expect no red errors (the journeys fail on any
  `console.error` in Chromium, so a difference points at a browser-specific bug).

Checked: ______

## 9. The date and time field in the run form

Cuprite sets a `datetime-local` field by script. The offset and payload are proven; the native widget's keyboard is not.

- [ ] Open a workflow with a date and time input and press **Run** (or **Test run** on a draft) in the builder to open the form; **Run workflow** is the submit button inside it.
- [ ] Click into the field and type a date and time with the keyboard (digits, and the Arrow keys between day, month,
  year, hour and minute). Expect: each segment accepts digits and moves on, and **Run workflow** enables once the
  required fields are filled.
- [ ] Start the run and open its inputs on the run page. Expect: the instant matches what you typed, in your
  time zone.

Checked: ______

## 10. The slow blocks response

Only the wiring journey holds the Aixle block list for 1 s on purpose (the case where ports arrive after the first
measure); the other journeys open without a hold, so both orders are exercised there. This item checks a real slow network.

- [ ] In the browser's developer tools set the network throttle to "Slow 3G". Reload a canvas that has a Start-bound
  input on a Summarize block. Expect: when the groups appear the edge from Start to the input is drawn (it is not missing
  until a reload).
- [ ] Turn throttling off and reload on a warm cache. Expect the same edge.

Checked: ______

## 11. The "Edit allowed hosts" link

The link appears under a Read a URL node's Secret field only when the person can edit the workflow (the step is not
read-only) and the page knows the project. It leads to Project settings.

- [ ] As a person who can edit, select a Read a URL node. Expect the link "Edit allowed hosts" under the Secret field
  (also when no secret is picked), and that it opens Project settings.
- [ ] As a person who can only view the workflow (or on a read-only version). Expect no link.

Checked: ______
