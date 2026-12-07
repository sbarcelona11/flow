import { afterEach, describe, expect, it, vi } from 'vitest';

import { readStart, readTextOf } from './previewReads';

const rangeOf = (init?: RequestInit) => new Headers(init?.headers).get('Range');

describe('Projects/Workflows/canvas/previewReads', () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('retries once without a Range when the ranged request fails', async () => {
    const fetch = vi
      .spyOn(globalThis, 'fetch')
      .mockImplementationOnce(() => Promise.reject(new TypeError('Failed to fetch')))
      .mockImplementationOnce(async () => new Response('hello', { status: 200 }));

    await expect(readStart('/a')).resolves.toBe('hello');

    expect(fetch).toHaveBeenCalledTimes(2);
    expect(rangeOf(fetch.mock.calls[0][1])).toBe('bytes=0-4095');
    expect(rangeOf(fetch.mock.calls[1][1])).toBeNull();
  });

  it('retries without a Range after an error status, but not after an unsatisfiable range', async () => {
    const fetch = vi.spyOn(globalThis, 'fetch').mockImplementation(async (input, init) => {
      if (input === '/empty') return new Response('', { status: 416 });
      return rangeOf(init) ? new Response('', { status: 403 }) : new Response('fine', { status: 200 });
    });

    await expect(readStart('/b')).resolves.toBe('fine');
    await expect(readStart('/empty')).resolves.toBeNull();

    expect(fetch).toHaveBeenCalledTimes(3);
  });

  it('gives up with null when both requests fail, and tries again on the next read', async () => {
    const fetch = vi
      .spyOn(globalThis, 'fetch')
      .mockImplementation(() => Promise.reject(new TypeError('Failed to fetch')));

    await expect(readStart('/c')).resolves.toBeNull();
    expect(fetch).toHaveBeenCalledTimes(2);
    expect(readTextOf('/c')).toBeUndefined();

    fetch.mockImplementation(async () => new Response('back', { status: 206 }));
    await expect(readStart('/c')).resolves.toBe('back');
    expect(readTextOf('/c')).toBe('back');
    await readStart('/c');
    expect(fetch).toHaveBeenCalledTimes(3);
  });

  it('starts no more than four reads at once', async () => {
    let inFlight = 0;
    let peak = 0;
    const release: (() => void)[] = [];
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => {
      inFlight += 1;
      peak = Math.max(peak, inFlight);
      await new Promise<void>((resolve) => release.push(resolve));
      inFlight -= 1;
      return new Response('text', { status: 200 });
    });

    const all = Array.from({ length: 10 }, (_, i) => readStart(`/many/${i}`));
    await vi.waitFor(() => expect(release).toHaveLength(4));
    expect(inFlight).toBe(4);

    while (release.length > 0 || inFlight > 0) {
      release.shift()?.();
      await new Promise((resolve) => setTimeout(resolve, 0));
    }
    const texts = await Promise.all(all);

    expect(peak).toBe(4);
    expect(texts).toEqual(Array(10).fill('text'));
  });
});
