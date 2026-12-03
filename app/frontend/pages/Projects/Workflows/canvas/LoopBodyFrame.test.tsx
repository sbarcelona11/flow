import '@testing-library/jest-dom/vitest';
import { describe, expect, it, vi } from 'vitest';

import { renderPage, screen, userEvent, within } from 'test/renderPage';

import { layoutBody, type LoopBody, type LoopBodyStep } from './loopBody';
import { LoopFrameCard } from './LoopBodyFrame';

const outline = (key: string, patch: Partial<LoopBodyStep> = {}): LoopBodyStep => ({
  key,
  name: `Step ${key}`,
  kind: 'agent',
  position: null,
  dependsOn: [],
  ...patch,
});

const overlap = (a: { x: number; y: number }, b: { x: number; y: number }, box: { width: number; height: number }) =>
  Math.abs(a.x - b.x) < box.width && Math.abs(a.y - b.y) < box.height;

describe('Projects/Workflows/canvas/loopFrame layoutBody', () => {
  it('keeps the shape of stored positions and moves them to the frame corner', () => {
    const { boxes } = layoutBody([
      outline('1', { position: { x: 1000, y: 500 } }),
      outline('2', { position: { x: 1360, y: 500 }, dependsOn: ['1'] }),
    ]);

    const [first, second] = boxes;
    expect(first.y).toBe(second.y);
    expect(second.x).toBeGreaterThan(first.x);
    expect(first.x).toBeLessThan(40);
  });

  it('lays out steps with no stored position, in order and apart from one another', () => {
    const { boxes, size, box } = layoutBody([
      outline('1'),
      outline('2', { dependsOn: ['1'] }),
      outline('3', { dependsOn: ['1'] }),
    ]);

    expect(boxes.map((placed) => placed.key)).toEqual(['1', '2', '3']);
    for (const a of boxes) {
      for (const b of boxes) if (a !== b) expect(overlap(a, b, box)).toBe(false);
      expect(a.x + box.width).toBeLessThanOrEqual(size.width);
      expect(a.y + box.height).toBeLessThanOrEqual(size.height);
    }
  });

  it('draws an edge only between steps the body has', () => {
    const { edges } = layoutBody([outline('1'), outline('2', { dependsOn: ['1', 'gone'] })]);

    expect(edges.map((edge) => `${edge.from}->${edge.to}`)).toEqual(['1->2']);
  });

  it('gives an empty body a frame of its own', () => {
    const { boxes, size } = layoutBody([]);

    expect(boxes).toEqual([]);
    expect(size.width).toBeGreaterThan(0);
  });
});

const ready: LoopBody = {
  bodyId: 40,
  name: 'Invoices / Per client',
  available: true,
  editPath: '/company/projects/7/workflows/40/builder',
  steps: [outline('11', { name: 'Write the card' }), outline('12', { name: 'Send the card', dependsOn: ['11'] })],
};

const show = (props: Partial<Parameters<typeof LoopFrameCard>[0]> = {}) => {
  const retry = vi.fn();
  renderPage(<LoopFrameCard loopName="Per client" status="ready" body={ready} retry={retry} {...props} />);
  return retry;
};

describe('Projects/Workflows/canvas/LoopBodyFrame', () => {
  it('shows the body locked, its steps by name and a link to open it', () => {
    show();

    expect(screen.getByText('Invoices / Per client')).toBeInTheDocument();
    const steps = within(screen.getByRole('list', { name: 'Steps of the body' })).getAllByRole('listitem');
    expect(steps.map((item) => item.textContent)).toEqual(['Write the card, agent', 'Send the card, agent']);
    expect(screen.getByRole('link', { name: 'Open body' })).toHaveAttribute(
      'href',
      '/company/projects/7/workflows/40/builder',
    );
  });

  it('has nothing to edit: no inputs and no buttons, and the steps are not focusable', () => {
    show();

    expect(screen.queryAllByRole('textbox')).toHaveLength(0);
    expect(screen.queryAllByRole('button')).toHaveLength(0);
    for (const item of screen.getAllByRole('listitem')) expect(item).not.toHaveAttribute('tabindex');
  });

  it('says Body unavailable, with no link, when the body is archived or hidden', () => {
    show({ body: { bodyId: 40, name: null, available: false, editPath: null, steps: [] } });

    expect(screen.getByText('Body unavailable')).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: 'Open body' })).not.toBeInTheDocument();
  });

  it('says it is loading while the body is read', () => {
    show({ status: 'loading', body: null });
    expect(screen.getByRole('status')).toHaveTextContent('Loading the body');
  });

  it('retries a body that could not be read', async () => {
    const retry = show({ status: 'failed', body: null });

    expect(screen.getByRole('alert')).toHaveTextContent('The body could not be loaded');
    await userEvent.click(screen.getByRole('button', { name: 'Try again' }));

    expect(retry).toHaveBeenCalledTimes(1);
  });
});
