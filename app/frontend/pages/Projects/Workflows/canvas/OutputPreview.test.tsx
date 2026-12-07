import '@testing-library/jest-dom/vitest';
import { act } from 'react';
import { describe, expect, it, vi } from 'vitest';

import type { Step, WorkflowRunAsset } from '@/types/generated';
import { buildBlock } from 'test/factories/moduleBlock';
import { buildWorkflowRunAsset } from 'test/factories/workflowRunAsset';
import { flowViewport } from 'test/reactFlowEnvironment';
import { renderPage, screen, userEvent, waitFor, within } from 'test/renderPage';

import { draftBlockStep } from '../builderDraft';

import { buildOverlay, createOverlayStore, type OverlayStepRun, type OverlayStore } from './runOverlay';
import WorkflowCanvas from './WorkflowCanvas';

const block = buildBlock({ key: 'acme/crm-read@1', label: 'CRM read' });
const step: Step = { ...draftBlockStep([], block), id: 1, position: 1, name: 'Read the CRM' };

const stepRun = (overrides: Partial<OverlayStepRun> = {}): OverlayStepRun => ({
  id: 2,
  stepId: 1,
  stepName: 'Read the CRM',
  state: 'completed',
  errorMessage: null,
  awaitedReviewers: [],
  startedAt: null,
  completedAt: null,
  ...overrides,
});

let nextId = 100;
const output = (name: string, contentType: string, overrides: Partial<WorkflowRunAsset> = {}) => {
  const id = (nextId += 1);
  return buildWorkflowRunAsset({
    id,
    name,
    contentType,
    fileSize: 2048,
    producedByStepRunId: 2,
    downloadUrl: `/api/v1/projects/7/workflow_runs/42/workflow_run_assets/${id}/download`,
    ...overrides,
  });
};

const overlayOf = (assets: WorkflowRunAsset[], stepRuns = [stepRun()]) =>
  buildOverlay({ runId: 42, live: false, stepRuns, assets, drawnStepIds: new Set([1]), stale: false });

const storeWith = (assets: WorkflowRunAsset[]) => {
  const store = createOverlayStore();
  store.set(overlayOf(assets));
  return store;
};

const show = (store?: OverlayStore, onSelect = vi.fn()) =>
  renderPage(
    <div style={{ width: 1200, height: 600 }}>
      <WorkflowCanvas
        steps={[step]}
        issues={[]}
        blocks={[block]}
        selection={null}
        readOnly
        onSelect={onSelect}
        overlayStore={store}
      />
    </div>,
  );

const preview = () => screen.getByRole('button', { name: 'Open outputs of Read the CRM' });
const canvas = () => screen.getByRole('region', { name: 'Workflow canvas' });

async function zoom(direction: 'Zoom Out' | 'Zoom In', done: (zoom: number) => boolean) {
  for (let i = 0; i < 20 && !done(flowViewport(canvas()).zoom); i++)
    await userEvent.click(screen.getByRole('button', { name: direction }));
}

const answerWith = (response: () => Promise<Response>) => vi.spyOn(globalThis, 'fetch').mockImplementation(response);

describe('Projects/Workflows/canvas/OutputPreview', () => {
  it('shows an image output as a lazy 96 px thumbnail', () => {
    const chart = output('chart.png', 'image/png');
    show(storeWith([chart]));

    const image = within(preview()).getByAltText('chart.png');
    expect(image).toHaveAttribute('src', chart.downloadUrl);
    expect(image).toHaveAttribute('loading', 'lazy');
    expect(image).toHaveAttribute('width', '96');
  });

  it('shows the first four lines of a text output, fetched once', async () => {
    const notes = output('notes.txt', 'text/plain');
    const fetch = answerWith(async () => new Response('one\ntwo\nthree\nfour\nfive', { status: 206 }));
    const store = storeWith([notes]);
    show(store);

    await waitFor(() => expect(preview()).toHaveTextContent('one two three four'));
    expect(preview()).not.toHaveTextContent('five');
    expect(fetch).toHaveBeenCalledTimes(1);
    expect(fetch.mock.calls[0][0]).toBe(notes.downloadUrl);
    expect(new Headers(fetch.mock.calls[0][1]?.headers).get('Range')).toBe('bytes=0-4095');

    act(() => store.set(overlayOf([notes], [stepRun({ id: 1, state: 'failed' }), stepRun()])));
    expect(screen.getByRole('group', { name: 'Run state of Read the CRM' })).toHaveTextContent('attempt 2');
    await zoom('Zoom Out', (z) => z < 0.6);
    expect(screen.getByText('1 output')).toBeInTheDocument();
    await zoom('Zoom In', (z) => z >= 0.6);

    expect(preview()).toHaveTextContent('one two three four');
    expect(fetch).toHaveBeenCalledTimes(1);
  });

  it('reads no more than 4 KB', async () => {
    answerWith(async () => new Response(`${'x'.repeat(4096)}${'y'.repeat(46 * 1024)}`, { status: 200 }));
    show(storeWith([output('big.log', 'text/plain')]));

    const text = await within(preview()).findByText(/^x+$/);
    expect(text.textContent).toHaveLength(4096);
    expect(preview()).not.toHaveTextContent('y');
  });

  it('pretty-prints the top keys of a JSON output', async () => {
    answerWith(async () => new Response('{"id":7,"customer":{"name":"Ada"},"total":12}', { status: 206 }));
    show(storeWith([output('order.json', 'application/json')]));

    const text = await within(preview()).findByText(/"id": 7/);
    expect(text.textContent).toBe('{\n  "id": 7,\n  "customer": {…},\n  "total": 12');
  });

  it.each([
    ['a network error', () => Promise.reject(new TypeError('Failed to fetch'))],
    ['an error status', async () => new Response('Not found', { status: 404 })],
  ])('falls back to name, size and icon when the fetch fails: %s', async (_case, response) => {
    const fetch = answerWith(response);
    show(storeWith([output('notes.txt', 'text/plain')]));

    await waitFor(() => expect(fetch).toHaveBeenCalled());
    await waitFor(() => expect(preview()).toHaveAttribute('data-preview', 'file'));
    expect(preview()).toHaveTextContent('notes.txt');
    expect(preview()).toHaveTextContent('2.0 KB');
    expect(within(preview()).getByTestId('output-type-icon')).toBeInTheDocument();
    expect(screen.queryByRole('alert')).not.toBeInTheDocument();
  });

  it('reads the text again without a Range when the ranged request fails', async () => {
    const fetch = vi
      .spyOn(globalThis, 'fetch')
      .mockImplementationOnce(() => Promise.reject(new TypeError('Failed to fetch')))
      .mockImplementation(async () => new Response('one\ntwo', { status: 200 }));
    show(storeWith([output('retry.txt', 'text/plain')]));

    await waitFor(() => expect(preview()).toHaveTextContent('one two'));
    expect(fetch).toHaveBeenCalledTimes(2);
    expect(new Headers(fetch.mock.calls[1][1]?.headers).get('Range')).toBeNull();
  });

  it('shows the first output and +n', () => {
    show(storeWith([output('a.png', 'image/png'), output('b.png', 'image/png'), output('c.zip', 'application/zip')]));

    expect(within(preview()).getByAltText('a.png')).toBeInTheDocument();
    expect(within(preview()).queryByAltText('b.png')).not.toBeInTheDocument();
    expect(preview()).toHaveTextContent('+2');
  });

  it('shows only the count below zoom 0.6', async () => {
    show(storeWith([output('a.png', 'image/png'), output('b.png', 'image/png'), output('c.zip', 'application/zip')]));

    await zoom('Zoom Out', (z) => z < 0.6);

    expect(screen.getByText('3 outputs')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Open outputs of Read the CRM' })).not.toBeInTheDocument();
    expect(screen.queryByAltText('a.png')).not.toBeInTheDocument();
  });

  it('opens the asset viewer with the step outputs', async () => {
    const onSelect = vi.fn();
    show(storeWith([output('a.png', 'image/png'), output('b.png', 'image/png')]), onSelect);

    await userEvent.click(preview());

    const dialog = await screen.findByRole('dialog');
    expect(dialog).toHaveTextContent('a.png');
    expect(dialog).toHaveTextContent('1 / 2');
    await userEvent.click(within(dialog).getByRole('button', { name: 'Next asset' }));
    expect(dialog).toHaveTextContent('b.png');
    expect(onSelect).not.toHaveBeenCalled();
  });

  it('fetches nothing without an overlay', () => {
    const fetch = vi.spyOn(globalThis, 'fetch');
    show();

    expect(screen.queryByRole('button', { name: /^Open outputs of/ })).not.toBeInTheDocument();
    expect(fetch).not.toHaveBeenCalled();
  });
});
