import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { buildStep } from 'test/factories/step';
import { answerFetch, jsonResponse } from 'test/fetchStub';
import { renderPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { MakeLoopDialog } from './MakeLoopDialog';

const PREVIEW = 'POST /company/projects/7/workflows/3/loops/preview';
const CREATE = 'POST /company/projects/7/workflows/3/loops';

const steps = [
  buildStep({
    id: 1,
    position: 1,
    name: 'List the clients',
    outputAssetSpecs: [
      { name: 'clients.json', assetType: 'file', required: true },
      { name: 'notes.md', assetType: 'file', required: true },
    ],
  }),
  buildStep({ id: 2, position: 2, name: 'Write the card', dependsOnStepIds: [1] }),
  buildStep({ id: 3, position: 3, name: 'Send the card', dependsOnStepIds: [2] }),
  buildStep({ id: -1, position: 4, name: 'Brand new' }),
];

const startOutputs = [{ key: 'input.clients', type: 'list<aixle/record@1>', label: 'Clients', triggers: ['webhook'] }];

const plan = (overrides: Record<string, unknown> = {}) => ({
  bodySteps: [{ key: 'write_the_card', name: 'Write the card', kind: 'agent', dependsOn: [] }],
  bodyInputs: [
    { name: 'item', label: 'Item', type: 'aixle/record@1', required: true, boundTo: null },
    {
      name: 'list_the_clients_notes',
      label: 'Notes',
      type: 'aixle/file@1',
      required: true,
      boundTo: { output: { step: 1, file: 'notes.md' } },
    },
  ],
  node: { kindConfig: { for_each: {} }, position: { x: 0, y: 0 } },
  collects: [{ stepKey: 'write_the_card', outputName: 'card.md' }],
  dependencies: [1],
  repoints: [],
  warnings: [],
  ...overrides,
});

function show(props: Partial<Parameters<typeof MakeLoopDialog>[0]> = {}) {
  const all = {
    projectId: 7,
    workflowId: 3,
    workflowName: 'Invoices',
    steps,
    initialSelected: [2],
    dirty: false,
    startOutputs,
    onClose: vi.fn(),
    onMade: vi.fn(),
    ...props,
  };
  renderPage(<MakeLoopDialog {...all} />);
  return all;
}

const create = () => screen.getByRole('button', { name: 'Create loop' });

async function pickItems(label = 'List the clients: clients.json') {
  await userEvent.click(screen.getByRole('combobox', { name: 'Items' }));
  await userEvent.click(await screen.findByRole('option', { name: label }));
}

describe('Projects/Workflows/canvas/MakeLoopDialog', () => {
  it('starts with the canvas selection checked, and offers only saved steps', () => {
    answerFetch({ [PREVIEW]: { plan: plan() } });
    show({ initialSelected: [2, 3] });

    const dialog = screen.getByRole('dialog', { name: 'Make loop' });
    expect(within(dialog).getByRole('checkbox', { name: 'Write the card' })).toBeChecked();
    expect(within(dialog).getByRole('checkbox', { name: 'Send the card' })).toBeChecked();
    expect(within(dialog).getByRole('checkbox', { name: 'List the clients' })).not.toBeChecked();
    expect(within(dialog).getByRole('checkbox', { name: 'Brand new (not saved yet)' })).toBeDisabled();
  });

  it('asks to save the workflow first while the draft has changes, and sends nothing', async () => {
    answerFetch({ [PREVIEW]: { plan: plan() }, [CREATE]: {} });
    show({ dirty: true });

    expect(screen.getByText('Save the workflow first')).toBeInTheDocument();
    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'Per client');

    expect(create()).toBeDisabled();
    expect(fetch).not.toHaveBeenCalled();
  });

  it('offers the earlier steps JSON files and the start lists, never a step that is in the loop', async () => {
    answerFetch({ [PREVIEW]: { plan: plan() } });
    show({ initialSelected: [1, 2] });

    await userEvent.click(screen.getByRole('combobox', { name: 'Items' }));

    expect(screen.queryByRole('option', { name: 'List the clients: clients.json' })).not.toBeInTheDocument();
    expect(screen.getByRole('option', { name: 'Start: Clients' })).toBeInTheDocument();
  });

  it('previews what the loop would take and hand on, and sends nothing to create yet', async () => {
    answerFetch({ [PREVIEW]: { plan: plan() } });
    show();

    await pickItems();

    const inputs = await screen.findByRole('list', { name: 'Inputs of the loop body' });
    expect(
      within(inputs)
        .getAllByRole('listitem')
        .map((item) => item.textContent),
    ).toEqual([
      'item: aixle/record@1, each item of the list',
      'list_the_clients_notes: aixle/file@1, from List the clients: notes.md',
    ]);
    expect(
      within(screen.getByRole('list', { name: 'Outputs the loop collects' })).getByRole('listitem'),
    ).toHaveTextContent('Write the card: card.md, as a list');
    const [path, init] = vi.mocked(fetch).mock.calls[0];
    expect(String(path)).toBe('/company/projects/7/workflows/3/loops/preview');
    expect(JSON.parse(String(init?.body))).toEqual({
      stepIds: [2],
      items: { stepId: 1, file: 'clients.json' },
      name: 'Loop',
    });
    expect(vi.mocked(fetch).mock.calls.every(([url]) => String(url).endsWith('/preview'))).toBe(true);
  });

  it('shows the refusal sentence of a 422 and keeps Create loop disabled', async () => {
    const sentence =
      'Send the card reads the whole list of List the clients: clients.json, which a loop hands out item by item.';
    answerFetch({ [PREVIEW]: () => jsonResponse({ error: sentence }, 422) });
    show();
    await pickItems();
    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'Per client');

    const alert = await screen.findByRole('alert');
    expect(alert).toHaveTextContent(sentence);
    expect(create()).toBeDisabled();
    expect(create()).toHaveAccessibleDescription(expect.stringContaining(sentence));
  });

  it('treats an answer that is not the plan (a redirect to a page) as a refusal', async () => {
    answerFetch({ [PREVIEW]: () => new Response('<html>Sign in</html>', { status: 200 }) });
    show();
    await pickItems();
    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'Per client');

    expect(await screen.findByRole('alert')).toHaveTextContent('The loop could not be checked');
    expect(create()).toBeDisabled();
  });

  it('keeps Create loop disabled until the plan is valid and the loop has a name', async () => {
    answerFetch({ [PREVIEW]: { plan: plan() } });
    show();
    expect(create()).toBeDisabled();

    await pickItems();
    await screen.findByRole('list', { name: 'Inputs of the loop body' });
    expect(create()).toBeDisabled();

    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'Per client');
    await waitFor(() => expect(create()).toBeEnabled());
  });

  it('creates with the exact payload and hands the new step to the canvas', async () => {
    answerFetch({
      [PREVIEW]: { plan: plan() },
      [CREATE]: () => jsonResponse({ bodyId: 40, nodeStepId: 99, plan: plan() }, 201),
    });
    const props = show({ initialSelected: [3, 2] });
    await pickItems();
    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'Per client');
    await userEvent.type(screen.getByRole('textbox', { name: 'Item key' }), 'id');
    await waitFor(() => expect(create()).toBeEnabled());

    await userEvent.click(create());

    await waitFor(() => expect(props.onMade).toHaveBeenCalledWith(99));
    const post = vi
      .mocked(fetch)
      .mock.calls.filter(([url]) => String(url) === '/company/projects/7/workflows/3/loops')
      .map(([, init]) => JSON.parse(String(init?.body)));
    expect(post).toEqual([
      { stepIds: [2, 3], items: { stepId: 1, file: 'clients.json' }, name: 'Per client', itemKey: 'id' },
    ]);
  });

  it('sends a start list as the context and says the body stays if the draft is discarded', async () => {
    answerFetch({ [PREVIEW]: { plan: plan() } });
    show();
    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'Per client');

    await pickItems('Start: Clients');

    await screen.findByRole('list', { name: 'Inputs of the loop body' });
    const [, init] = vi.mocked(fetch).mock.calls.at(-1) ?? [];
    expect(JSON.parse(String(init?.body))).toEqual({
      stepIds: [2],
      items: { context: 'input.clients' },
      name: 'Per client',
    });
    expect(
      screen.getByText('The body is saved now as Invoices / Per client and stays if you discard this draft.'),
    ).toBeInTheDocument();
  });

  it('shows the server sentence when creating is refused, and keeps the form', async () => {
    answerFetch({
      [PREVIEW]: { plan: plan() },
      [CREATE]: () => jsonResponse({ error: 'A workflow named Invoices / Per client already exists.' }, 422),
    });
    show();
    await pickItems();
    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'Per client');
    await waitFor(() => expect(create()).toBeEnabled());

    await userEvent.click(create());

    expect(await screen.findByRole('alert')).toHaveTextContent(
      'A workflow named Invoices / Per client already exists.',
    );
    expect(screen.getByRole('textbox', { name: 'Name' })).toHaveValue('Per client');
  });

  it('treats a create that answers with a page instead of the loop as refused', async () => {
    answerFetch({ [PREVIEW]: { plan: plan() }, [CREATE]: () => new Response('<html>denied</html>', { status: 200 }) });
    const props = show();
    await pickItems();
    await userEvent.type(screen.getByRole('textbox', { name: 'Name' }), 'Per client');
    await waitFor(() => expect(create()).toBeEnabled());

    await userEvent.click(create());

    expect(await screen.findByRole('alert')).toHaveTextContent('The loop was not made');
    expect(props.onMade).not.toHaveBeenCalled();
  });
});
